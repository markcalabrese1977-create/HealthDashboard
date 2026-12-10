import Foundation
import HealthKit

// App-target only. A HealthKit query whose continuation is resumed exactly once, and which is STOPPED when
// the awaiting task is cancelled. Before this, cancelling a fetch (expiry, timeout, abandon) never reached
// HealthKit: every query site used a bare withCheckedThrowingContinuation, so a cancelled fetch only
// finished when each query's own callback fired, which never happens while the process is suspended.
//
// Exactly-once is guaranteed by `finished` under one lock: the first of {result callback, error callback,
// task cancellation} resumes the continuation; every later one is ignored.

/// What a query needs from its store. HKHealthStore conforms; tests substitute a fake.
nonisolated protocol HealthQueryHost: AnyObject {
    func execute(_ query: HKQuery)
    func stop(_ query: HKQuery)
}

extension HKHealthStore: HealthQueryHost {}

nonisolated final class QueryContinuation<T: Sendable>: @unchecked Sendable {

    private let host: HealthQueryHost
    // Recursive: a host (or a test fake) may invoke the result callback synchronously from execute().
    private let lock = NSRecursiveLock()
    private var cont: CheckedContinuation<T, Error>?
    private var query: HKQuery?
    private var cancelled = false
    private var finished = false
    private var resumes = 0
    private var stops = 0

    init(host: HealthQueryHost) {
        self.host = host
    }

    /// How many times the underlying continuation was resumed (1 after any completed run). For tests.
    var resumeCount: Int { lock.lock(); defer { lock.unlock() }; return resumes }
    /// How many times the query was stopped (at most 1). For tests.
    var stopCount: Int { lock.lock(); defer { lock.unlock() }; return stops }

    fileprivate func begin(_ c: CheckedContinuation<T, Error>) {
        let alreadyCancelled: Bool = lock.withLock {
            if cancelled {
                finished = true
                resumes += 1
                return true
            }
            cont = c
            return false
        }
        if alreadyCancelled { c.resume(throwing: CancellationError()) }
    }

    /// Registers and starts the query. Skipped if the task was already cancelled.
    func run(_ query: HKQuery) {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled, !finished else { return }
        self.query = query
        // Under the lock so a cancellation can never slip in between "registered" and "started": it either
        // sees no query (and run is skipped above) or sees a running one and stops it.
        host.execute(query)
    }

    func resume(returning value: T) {
        if let c = take() { c.resume(returning: value) }
    }

    func resume(throwing error: Error) {
        if let c = take() { c.resume(throwing: error) }
    }

    private func take() -> CheckedContinuation<T, Error>? {
        lock.withLock {
            guard !finished, let c = cont else { return nil }
            finished = true
            resumes += 1
            cont = nil
            return c
        }
    }

    fileprivate func cancel() {
        let (c, q): (CheckedContinuation<T, Error>?, HKQuery?) = lock.withLock {
            cancelled = true
            guard !finished, let c = cont else { return (nil, nil) }   // before begin(): begin resumes it
            finished = true
            resumes += 1
            cont = nil
            if query != nil { stops += 1 }
            return (c, query)
        }
        if let q { host.stop(q) }
        c?.resume(throwing: CancellationError())
    }
}

/// Runs one HealthKit query to completion, or stops it if the calling task is cancelled.
/// `start` builds the query and calls `cont.run(query)`; its callbacks call `cont.resume(...)`.
/// `label` names the query for the DEBUG per-query timing of background fetches (see QueryTiming.swift).
nonisolated func cancellableQuery<T: Sendable>(
    on host: HealthQueryHost,
    label: String? = nil,
    _ start: (QueryContinuation<T>) -> Void
) async throws -> T {
    let box = QueryContinuation<T>(host: host)
    #if DEBUG
    let timing = QueryTiming.current
    let began = ContinuousClock.now
    var status = "ok"
    defer { timing?.record(label: label ?? "unlabelled", start: began, end: ContinuousClock.now, status: status) }
    #endif
    do {
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
                box.begin(c)
                start(box)
            }
        } onCancel: {
            box.cancel()
        }
    } catch {
        #if DEBUG
        status = error is CancellationError ? "cancelled" : "error"
        #endif
        throw error
    }
}
