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
            reloadTimelines: { WidgetCenter.shared.reloadTimelines(ofKind: "HealthDashboardWidget") }
        )
    }

    private let deps: Dependencies
    private var lastIngested: (generation: Int, result: Result)?
    private var lastSentWatchContent: Data?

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

        let divergence = DivergenceReason.make(result: readiness, manual: manual)
        deps.saveProjection(
            WidgetProjection(
                truth: readiness.truth,
                flagCount: readiness.flags.count,
                rhr: last.restingHR.map { Int($0.rounded()) },
                hrv: last.hrvMS.map { Int($0.rounded()) },
                sleepHours: last.sleepHours,
                rhrSeries: DaySeries.aligned(points, days: 28) { $0.restingHR },
                hrvSeries: DaySeries.aligned(points, days: 28) { $0.hrvMS },
                sleepSeries: DaySeries.aligned(points, days: 28) { $0.sleepHours },
                updatedAt: snapshot.updatedAt,
                divergenceReason: divergence
            )
        )

        sendWatchIfChanged(readiness: readiness, divergence: divergence, points: points, now: now)
        deps.reloadTimelines()

        let result = Result(generation: generation, points: points, snapshot: snapshot, readiness: readiness)
        if let generation { lastIngested = (generation, result) }
        return .ran(result)
    }

    /// The payload's own `updatedAt` always moves, so equality is judged on what the Watch displays.
    private struct WatchContent: Codable {
        let result: ReadinessResult
        let last7Days: [DailyHealthPoint]
        let divergenceReason: DivergenceReason?
    }

    private func sendWatchIfChanged(readiness: ReadinessResult, divergence: DivergenceReason?, points: [DailyHealthPoint], now: Date) {
        let last7 = Array(points.suffix(7).reversed())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let content = try? encoder.encode(WatchContent(result: readiness, last7Days: last7, divergenceReason: divergence))
        if let content, content == lastSentWatchContent { return }
        let sent = deps.sendWatch(WatchPayload(result: readiness, last7Days: last7, updatedAt: now, divergenceReason: divergence))
        if sent { lastSentWatchContent = content }
    }
}
