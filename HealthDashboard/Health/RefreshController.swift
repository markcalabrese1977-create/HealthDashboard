import Foundation
import Observation
import os

// App-target only. Owns the state of one "refresh from HealthKit" at a time and guarantees it can
// not hang: the fetch is raced against a timeout, and a fetch that finishes after it was timed out
// or superseded is dropped before it can write anything.

enum RefreshTuning {
    /// How long one refresh (authorization + 28-day fetch) may run before it is abandoned.
    static let refreshTimeoutSeconds: TimeInterval = 45
}

enum RefreshError: LocalizedError {
    case timedOut
    /// The system expired the background time the refresh was running under.
    case expired

    var errorDescription: String? {
        switch self {
        case .timedOut: return "Refresh timed out after \(Int(RefreshTuning.refreshTimeoutSeconds)) s — tap to retry."
        case .expired: return "Refresh stopped: the system ended its background time — tap to retry."
        }
    }
}

/// Which refreshes may START given the app state. The launch, scene and auto-loop refreshes belong to a
/// visible app: a HealthKit background launch builds the scene too, and its `.task` must not start a
/// foreground-source fetch that then runs unattended. A user tap and the observer are never gated here.
enum RefreshGate {
    static func mayStart(source: RefreshSource, appState: String) -> Bool {
        switch source {
        // Only a state known to be on screen. "background" and anything unrecognised ("unknown") are blocked.
        case .foreground, .autoLoop: return appState == "active" || appState == "inactive"
        case .userTap, .observer: return true
        }
    }
}

@MainActor
@Observable
final class RefreshController {

    enum Outcome: Equatable {
        case applied
        case skippedAlreadyRefreshing
        case failed
        case timedOut
        /// The system expired the background time the run was using; the run ended and the fetch was dropped.
        case expired
        case superseded
        /// Exited before fetching: the device is locked, so HealthKit data is inaccessible.
        case protectedDataUnavailable
    }

    private(set) var isRefreshing = false
    private(set) var errorText: String?
    /// Status line beside "As of": why a tap did nothing, or when the data was last confirmed current.
    private(set) var refreshNote: String?

    private let timeoutSeconds: TimeInterval
    private let abandonInFlight: @MainActor () -> Void
    private let backgroundWork: BackgroundWork
    private let stateProvider: @MainActor () -> AppStateSnapshot
    private var generation = 0
    /// Ends the run in flight (if any) with `.expired`. Set only while a run is awaiting its fetch.
    private var expireRun: (@MainActor () -> Void)?

    /// - Parameter abandonInFlight: called on timeout so the shared HealthKit fetch is dropped and the
    ///   next refresh starts a new one instead of rejoining the hung one.
    init(timeoutSeconds: TimeInterval = RefreshTuning.refreshTimeoutSeconds,
         abandonInFlight: @escaping @MainActor () -> Void = {},
         backgroundWork: BackgroundWork = .shared,
         stateProvider: @escaping @MainActor () -> AppStateSnapshot = { AppStateSnapshot.current() }) {
        self.timeoutSeconds = timeoutSeconds
        self.abandonInFlight = abandonInFlight
        self.backgroundWork = backgroundWork
        self.stateProvider = stateProvider
    }

    /// The system expired the background time: drop the in-flight fetch and end the run now, so the run
    /// does not wait for a fetch (or a watchdog sleep) that cannot progress while the process is suspended.
    private func expire() {
        abandonInFlight()
        expireRun?()
    }

    /// Invalidates the run in flight: its result will be dropped when (if) it arrives.
    func supersedeCurrentRun() {
        generation += 1
        isRefreshing = false
    }

    /// Runs one refresh. `apply` is the only place results are written (history, snapshot, readiness,
    /// widget, Watch); it is called at most once, and only if this run is still current.
    @discardableResult
    func run(
        source: RefreshSource,
        probe: RefreshProbe? = nil,
        now: Date = Date(),
        fetch: @escaping @MainActor @Sendable () async throws -> [DailyHealthPoint],
        apply: @MainActor ([DailyHealthPoint]) -> Void
    ) async -> Outcome {
        guard !isRefreshing else {
            if source == .userTap { refreshNote = "Already refreshing…" }
            return .skippedAlreadyRefreshing
        }

        // Locked device: HealthKit data is inaccessible, so a fetch could only hang. Exit early, as its
        // own outcome. Read on the main actor (this type is MainActor-isolated).
        let startState = stateProvider()
        // A run that begins in the background leaves a marker until it finishes, so one killed before it
        // could log shows up in the dump as "started, never finished".
        let markerID = startState.appState == "background"
            ? RunMarkers.begin(source: source.rawValue, state: startState) : nil
        defer { RunMarkers.finish(markerID) }
        guard startState.protectedDataAvailable else {
            #if DEBUG
            RefreshDurationLog.record(RefreshDurationEntry(
                date: now, ms: 0, outcome: RefreshDurationLog.protectedDataUnavailableOutcome,
                source: source.rawValue, joined: false,
                appStateStart: startState.appState, appStateEnd: startState.appState,
                protectedDataAtStart: false, protectedDataAtEnd: false))
            #endif
            return .protectedDataUnavailable
        }

        isRefreshing = true
        errorText = nil
        refreshNote = nil
        generation += 1
        let myGeneration = generation

        // Keep the process alive through the fetch and the apply; if the system expires it first, drop the
        // in-flight fetch so the next refresh starts clean. Ended exactly once on every path out.
        // On expiry the run itself ends too (`expire`): the 45 s watchdog below is a sleep and cannot fire
        // while the process is suspended, so without this the run would sit until the next wake.
        let backgroundID = backgroundWork.begin(name: "refresh") { [weak self] in self?.expire() }
        defer { backgroundWork.end(backgroundID); expireRun = nil }

        let timeout = timeoutSeconds
        #if DEBUG
        let clock = ContinuousClock()
        let started = clock.now
        #endif
        let result: Result<[DailyHealthPoint], Error> = await withCheckedContinuation { cont in
            let once = OSAllocatedUnfairLock(initialState: false)
            // True for exactly the first caller; the loser's result is discarded.
            @Sendable func claim() -> Bool {
                once.withLock { done in
                    if done { return false }
                    done = true
                    return true
                }
            }
            // Unstructured on purpose: a structured group would wait for a hung fetch to finish.
            let fetchTask = Task { @MainActor in
                do {
                    let points = try await fetch()
                    if claim() { cont.resume(returning: .success(points)) }
                } catch {
                    if claim() { cont.resume(returning: .failure(error)) }
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if claim() {
                    fetchTask.cancel()
                    cont.resume(returning: .failure(RefreshError.timedOut))
                }
            }
            // Expiry: same claim, so exactly one of fetch / timeout / expiry ends the run.
            self.expireRun = {
                if claim() {
                    fetchTask.cancel()
                    cont.resume(returning: .failure(RefreshError.expired))
                }
            }
        }

        // A newer run (or an explicit supersede) owns the state now.
        #if DEBUG
        // Wall-clock from authorization + fetch start to completion, before apply runs.
        let endState = stateProvider()
        let outcomeName: String = {
            switch result {
            case .success: return "success"
            case .failure(let e):
                if case RefreshError.timedOut = e { return "timeout" }
                if case RefreshError.expired = e { return "expired" }
                return "error"
            }
        }()
        let failure: String? = { if case .failure(let e) = result, outcomeName == "error" { return RefreshDurationLog.describe(e) } else { return nil } }()
        RefreshDurationLog.record(RefreshDurationEntry(
            date: now,
            ms: RefreshDurationLog.milliseconds(started.duration(to: clock.now)),
            outcome: outcomeName,
            source: source.rawValue,
            joined: probe?.joined ?? false,
            appStateStart: startState.appState,
            appStateEnd: endState.appState,
            protectedDataAtStart: startState.protectedDataAvailable,
            protectedDataAtEnd: endState.protectedDataAvailable,
            errorDescription: failure
        ))
        #endif

        // supersedeCurrentRun() already released isRefreshing, so a newer run's flag is not touched here.
        guard myGeneration == generation else { return .superseded }

        switch result {
        case .success(let points):
            apply(points)
            refreshNote = "Up to date · " + Self.timeString(now)
            isRefreshing = false
            return .applied
        case .failure(let error):
            let isTimeout: Bool = { if case RefreshError.timedOut = error { return true } else { return false } }()
            let isExpired: Bool = { if case RefreshError.expired = error { return true } else { return false } }()
            errorText = error.localizedDescription
            if isTimeout {
                generation += 1          // anything the abandoned fetch still produces is an orphan
                abandonInFlight()
            }
            if isExpired {
                generation += 1          // the in-flight fetch was already dropped by `expire()`
            }
            isRefreshing = false
            return isTimeout ? .timedOut : (isExpired ? .expired : .failed)
        }
    }

    private static func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm"
        return f.string(from: date)
    }
}
