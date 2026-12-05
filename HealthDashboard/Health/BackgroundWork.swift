import UIKit
import os

// App-target only. Background-safety plumbing for HealthKit fetches (refresh-pipeline, commit A):
//   - BackgroundWork:          a UIKit background-task assertion that is ended exactly once, even if the
//                              system expires it before the work finishes.
//   - ObserverCompletionGate:  calls an HKObserverQuery completion handler exactly once, on whichever of
//                              "work finished" / "timeout" / "early exit" comes first.
//   - AppStateSnapshot:        app state + protected-data availability, read on the main actor.

// MARK: - Background task assertion

@MainActor
protocol BackgroundTaskProviding {
    /// Starts a background task. `expiration` is called synchronously on the main thread if the system
    /// expires the task; the task MUST be ended before that call returns.
    func begin(name: String, expiration: @escaping @MainActor () -> Void) -> Int
    func end(_ token: Int)
}

@MainActor
struct UIKitBackgroundTaskProvider: BackgroundTaskProviding {
    func begin(name: String, expiration: @escaping @MainActor () -> Void) -> Int {
        UIApplication.shared.beginBackgroundTask(withName: name) {
            // UIKit calls this on the main thread and requires endBackgroundTask before it returns.
            MainActor.assumeIsolated { expiration() }
        }.rawValue
    }

    func end(_ token: Int) {
        UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: token))
    }
}

@MainActor
final class BackgroundWork {

    static let shared = BackgroundWork(provider: UIKitBackgroundTaskProvider())

    private let provider: BackgroundTaskProviding
    private var nextID = 0
    private var live: [Int: Int] = [:]      // our id -> provider token; absent once ended

    init(provider: BackgroundTaskProviding) {
        self.provider = provider
    }

    /// Begins an assertion. `onExpire` runs if the system expires it; the assertion is then ended here.
    /// Returns an id for `end(_:)`.
    func begin(name: String, onExpire: @escaping @MainActor () -> Void = {}) -> Int {
        let id = nextID
        nextID += 1
        let token = provider.begin(name: name) { [weak self] in
            guard let self, self.live[id] != nil else { return }
            onExpire()
            self.finish(id)
        }
        live[id] = token
        return id
    }

    /// Ends the assertion. Safe to call more than once, and after expiry.
    func end(_ id: Int) {
        finish(id)
    }

    private func finish(_ id: Int) {
        guard let token = live.removeValue(forKey: id) else { return }
        provider.end(token)
    }
}

// MARK: - Observer completion

enum ObserverTuning {
    /// HKObserverQuery completion handlers must be called promptly or HealthKit may stop delivering.
    /// The handler is called after the work finishes, or after this long, whichever comes first.
    static let completionTimeoutSeconds: TimeInterval = 8
}

final class ObserverCompletionGate: @unchecked Sendable {

    enum Reason: String { case work, timeout, earlyExit, error }

    private let completion: () -> Void
    private let state = OSAllocatedUnfairLock<Reason?>(initialState: nil)

    init(completion: @escaping () -> Void) {
        self.completion = completion
    }

    /// The reason the handler was called, or nil if it has not been called yet.
    var completedBy: Reason? { state.withLock { $0 } }

    /// Calls the completion handler. Only the first call does anything. Returns whether it did.
    @discardableResult
    func complete(_ reason: Reason) -> Bool {
        let first = state.withLock { s -> Bool in
            if s != nil { return false }
            s = reason
            return true
        }
        if first { completion() }
        return first
    }

    /// Calls the handler with `.timeout` after `seconds` unless something completed it first.
    func armTimeout(seconds: TimeInterval) {
        Task.detached { [self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            complete(.timeout)
        }
    }
}

// MARK: - App state

struct AppStateSnapshot: Equatable {
    var appState: String               // active | inactive | background
    var protectedDataAvailable: Bool

    @MainActor
    static func current() -> AppStateSnapshot {
        let state: String
        switch UIApplication.shared.applicationState {
        case .active: state = "active"
        case .inactive: state = "inactive"
        case .background: state = "background"
        @unknown default: state = "unknown"
        }
        return AppStateSnapshot(appState: state,
                                protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable)
    }
}
