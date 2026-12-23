import Foundation
import WidgetKit
import os

// App-target only. The post-fetch steps, in one place, used by both the foreground refresh and the
// background observer delivery:
//   history save -> snapshot merge+save -> evaluate -> sleep composite -> widget projection ->
//   Watch send (skipped when unchanged) -> timeline reload.
// Every caller that attached to the same HealthKit fetch carries the same fetch generation. The first
// one runs the steps; the rest get the stored result back and run nothing.

@MainActor
final class RefreshPipeline {

    static let shared = RefreshPipeline(dependencies: .live)

    struct Result: Equatable {
        let generation: Int?
        let points: [DailyHealthPoint]
        let snapshot: SharedHealthSnapshot
        let readiness: ReadinessResult
    }

    enum Outcome: Equatable {
        case ran(Result)
        /// Another caller of the same fetch generation already ran the steps; this is its result.
        case alreadyIngested(Result)
        /// No points: nothing is written (an empty history must never replace a stored one).
        case emptyPoints
    }

    /// Everything the pipeline touches, injectable so tests can count calls and check order.
    struct Dependencies {
        var now: () -> Date
        var loadSnapshot: () -> SharedHealthSnapshot
        var saveSnapshot: (SharedHealthSnapshot) -> Void
        var saveHistory: ([DailyHealthPoint]) -> Void
        /// The store of record (expiry enforced), not a view's cached copy.
        var loadManual: () -> ManualReadinessInputs
        var evaluate: ([DailyHealthPoint], ManualReadinessInputs) -> ReadinessResult
        var attachSleepQuality: (inout ReadinessResult, [DailyHealthPoint], RefreshSource) -> Void
        var saveProjection: (WidgetProjection) -> Void
        /// Returns whether the payload was actually handed to WatchConnectivity.
        var sendWatch: (WatchPayload) -> Bool
        var reloadTimelines: () -> Void
        /// Self-report gate (S1): the true rated state for today (false whenever unrated, at any hour); the
        /// 04:00 night guard is applied at render time. Display only; the engine runs either way.
        var todayRevealed: (Date) -> Bool = { _ in true }
        /// No run has happened yet this launch: flip the reveal state on the stored projection instead.
        var restampStoredProjection: (Bool) -> Void = { _ in }
        /// Reveal-time capture (now, the day of the newest history point): SelfReportStore.captureReveal.
        /// Write-once per day; display and storage only.
        var captureReveal: (Date, String?) -> Void = { _, _ in }

        static let live = Dependencies(
            now: { Date() },
            loadSnapshot: { SharedStore.load() },
            saveSnapshot: { SharedStore.save($0) },
            saveHistory: { SharedStore.saveHistory($0) },
            loadManual: { SharedStore.loadManual() },
            evaluate: { ReadinessEngine.evaluate(history: $0, manual: $1) },
            attachSleepQuality: { result, history, source in
                result.sleepQuality = SleepQualityEngine.evaluate(
                    history: history,
                    todaySegments: HealthKitManager.shared.lastNightSegments,
                    dumpTrace: source != .observer   // headline-night trace (DEBUG print) only for foreground runs
                )
                SharedStore.saveSleepQuality(result.sleepQuality, dayISO: history.last?.dayISO)
            },
            saveProjection: { SharedStore.saveWidgetProjection($0) },
            sendWatch: { WatchSessionManager.shared.send($0) },
            reloadTimelines: { WidgetCenter.shared.reloadTimelines(ofKind: "HealthDashboardWidget") },
            todayRevealed: { SelfReportGate.todayRevealedState(now: $0, reports: SelfReportStore.load()) },
            restampStoredProjection: { revealed in
                guard let stored = SharedStore.loadWidgetProjection() else { return }
                SharedStore.saveWidgetProjection(stored.with(todayRevealed: revealed))
            },
            captureReveal: { now, latestDay in
                SelfReportStore.captureReveal(now: now, latestPointDayISO: latestDay, log: SharedStore.loadVerdictLog())
            }
        )
    }

    private let deps: Dependencies
    private var lastIngested: (generation: Int, result: Result)?
    private var lastSentWatchContent: Data?
    private var lastResult: Result?

    /// How long the most recent `ingest` call took, in milliseconds (also logged in DEBUG).
    private(set) var lastIngestMs: Int?

    init(dependencies: Dependencies) {
        self.deps = dependencies
    }

    @discardableResult
    func ingest(points: [DailyHealthPoint], generation: Int?, source: RefreshSource) -> Outcome {
        let clock = ContinuousClock()
        let started = clock.now
        let outcome = run(points: points, generation: generation, source: source)
        let elapsed = started.duration(to: clock.now).components
        let ms = Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
        lastIngestMs = ms
        #if DEBUG
        let kind: String
        switch outcome {
        case .ran: kind = "ran"
        case .alreadyIngested: kind = "joiner (not re-run)"
        case .emptyPoints: kind = "empty (no-op)"
        }
        let line = "⏱ ingest: \(ms) ms, \(kind), source=\(source.rawValue), generation=\(generation.map(String.init) ?? "nil")"
        // Logger only: the Xcode console mirrors os_log, so a print as well showed every line twice.
        Logger(subsystem: "com.calabrese.HealthDashboard", category: "Pipeline").log("\(line, privacy: .public)")
        #endif
        return outcome
    }

    private func run(points: [DailyHealthPoint], generation: Int?, source: RefreshSource) -> Outcome {
        guard let last = points.last else { return .emptyPoints }

        if let generation, let prior = lastIngested, prior.generation == generation {
            return .alreadyIngested(prior.result)
        }

        let now = deps.now()

        // History first, then the snapshot (the UI path's order).
        deps.saveHistory(points)
        let snapshot = SnapshotMerge.merged(deps.loadSnapshot(), with: last, now: now)
        deps.saveSnapshot(snapshot)

        // The stored manual inputs: Reality-check edits are saved to the store (persistManual) on the
        // same main-actor turn they are made, so a run always sees them.
        let manual = deps.loadManual()
        var readiness = deps.evaluate(points, manual)
        deps.attachSleepQuality(&readiness, points, source)
        // Today's verdict is in the log now: capture it if today was rated before it existed.
        deps.captureReveal(now, last.dayISO)

        let divergence = DivergenceReason.make(result: readiness, manual: manual)
        // The engine has run and logged either way; the self-report gate only decides what is displayed.
        let revealed = deps.todayRevealed(now)
        deps.saveProjection(WidgetProjection.make(readiness: readiness, snapshot: snapshot, history: points,
                                                  divergenceReason: divergence, todayRevealed: revealed))

        sendWatchIfChanged(readiness: readiness, divergence: divergence, points: points, now: now, revealed: revealed)
        deps.reloadTimelines()

        let result = Result(generation: generation, points: points, snapshot: snapshot, readiness: readiness)
        lastResult = result
        if let generation { lastIngested = (generation, result) }
        return .ran(result)
    }

    /// After a morning rating or skip: re-publish what the last run produced with the new reveal state,
    /// sending the Watch payload directly (not waiting for the next run).
    func republishSelfReport() {
        let now = deps.now()
        let revealed = deps.todayRevealed(now)
        guard let r = lastResult else {
            // Nothing ingested yet this launch: flip the stored projection; the launch refresh that is
            // about to run sends the Watch payload with the new state.
            deps.restampStoredProjection(revealed)
            deps.reloadTimelines()
            return
        }
        // Rated after today's verdict was already in: capture it now.
        deps.captureReveal(now, r.points.last?.dayISO)
        let divergence = DivergenceReason.make(result: r.readiness, manual: deps.loadManual())
        deps.saveProjection(WidgetProjection.make(readiness: r.readiness, snapshot: r.snapshot, history: r.points,
                                                  divergenceReason: divergence, todayRevealed: revealed))
        sendWatchIfChanged(readiness: r.readiness, divergence: divergence, points: r.points, now: now,
                           revealed: revealed, force: true)
        deps.reloadTimelines()
    }

    /// The payload's own `updatedAt` always moves, so equality is judged on what the Watch displays.
    private struct WatchContent: Codable {
        let result: ReadinessResult
        let last7Days: [DailyHealthPoint]
        let divergenceReason: DivergenceReason?
        let todayRevealed: Bool
    }

    private func sendWatchIfChanged(readiness: ReadinessResult, divergence: DivergenceReason?, points: [DailyHealthPoint],
                                    now: Date, revealed: Bool, force: Bool = false) {
        let last7 = Array(points.suffix(7).reversed())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let content = try? encoder.encode(WatchContent(result: readiness, last7Days: last7, divergenceReason: divergence,
                                                       todayRevealed: revealed))
        if !force, let content, content == lastSentWatchContent { return }
        let sent = deps.sendWatch(WatchPayload(result: readiness, last7Days: last7, updatedAt: now,
                                               divergenceReason: divergence, todayRevealed: revealed))
        if sent { lastSentWatchContent = content }
    }
}
