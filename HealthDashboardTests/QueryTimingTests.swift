import XCTest
import HealthKit
@testable import HealthDashboard

// RefreshGate: only a known on-screen state may start a foreground or autoLoop refresh.
// Per-query timing (DEBUG): background fetches only, one sample per query, saved when the fetch ends.

final class RefreshGateStrictTests: XCTestCase {

    func testOnlyActiveAndInactiveMayStartForegroundAndAutoLoop() {
        for source in [RefreshSource.foreground, .autoLoop] {
            XCTAssertTrue(RefreshGate.mayStart(source: source, appState: "active"))
            XCTAssertTrue(RefreshGate.mayStart(source: source, appState: "inactive"))
            XCTAssertFalse(RefreshGate.mayStart(source: source, appState: "background"))
            XCTAssertFalse(RefreshGate.mayStart(source: source, appState: "unknown"))
            XCTAssertFalse(RefreshGate.mayStart(source: source, appState: ""))
            XCTAssertFalse(RefreshGate.mayStart(source: source, appState: "Active"))   // exact strings only
        }
    }

    func testUserTapAndObserverAreStillNeverGated() {
        for state in ["active", "inactive", "background", "unknown"] {
            XCTAssertTrue(RefreshGate.mayStart(source: .userTap, appState: state), state)
            XCTAssertTrue(RefreshGate.mayStart(source: .observer, appState: state), state)
        }
    }
}

private final class TimingFakeHost: HealthQueryHost, @unchecked Sendable {
    private let lock = NSLock()
    private var _stopped = 0
    var onExecute: (@Sendable (HKQuery) -> Void)?
    var stopped: Int { lock.lock(); defer { lock.unlock() }; return _stopped }
    func execute(_ query: HKQuery) { onExecute?(query) }
    func stop(_ query: HKQuery) { lock.lock(); _stopped += 1; lock.unlock() }
}

private final class Slot<T>: @unchecked Sendable {
    private let lock = NSLock(); private var v: T?
    func set(_ x: T) { lock.lock(); v = x; lock.unlock() }
    func get() -> T? { lock.lock(); defer { lock.unlock() }; return v }
}

private func timingQuery() -> HKQuery {
    HKSampleQuery(sampleType: HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!,
                  predicate: nil, limit: 1, sortDescriptors: nil) { _, _, _ in }
}

/// A query that completes after `delayMs`.
private func timedQuery(_ host: TimingFakeHost, label: String?, delayMs: Int) async throws -> Int {
    let slot = Slot<QueryContinuation<Int>>()
    host.onExecute = { _ in
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(delayMs)) { slot.get()?.resume(returning: 1) }
    }
    return try await cancellableQuery(on: host, label: label) { c in slot.set(c); c.run(timingQuery()) }
}

final class QueryTimingTests: XCTestCase {

    private var defaults: UserDefaults!
    private var store: QueryTimingStore!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "QueryTimingTests.\(UUID().uuidString)")
        store = QueryTimingStore(defaults: defaults)
    }

    func testABackgroundFetchRecordsEachQueryWithLabelStartAndDuration() async throws {
        let host = TimingFakeHost()
        _ = try await QueryTiming.measured(background: true, scope: "narrow3", store: store) {
            _ = try await timedQuery(host, label: "sleepWindowRHR.hr", delayMs: 60)
            _ = try await timedQuery(host, label: "sleepWindowHRV.hrv", delayMs: 10)
            return 0
        }
        let entry = try XCTUnwrap(store.load().last)
        XCTAssertEqual(entry.scope, "narrow3")
        XCTAssertEqual(entry.outcome, "ok")
        XCTAssertEqual(entry.samples.map(\.label), ["sleepWindowRHR.hr", "sleepWindowHRV.hrv"])
        XCTAssertTrue(entry.samples.allSatisfy { $0.status == "ok" })
        XCTAssertGreaterThanOrEqual(entry.samples[0].ms, 55)
        XCTAssertGreaterThanOrEqual(entry.samples[1].startMs, entry.samples[0].startMs + entry.samples[0].ms - 5,
                                    "the second query started after the first ended")
        XCTAssertGreaterThanOrEqual(entry.totalMs, entry.samples[1].startMs + entry.samples[1].ms)
    }

    func testAForegroundFetchRecordsNothing() async throws {
        let host = TimingFakeHost()
        _ = try await QueryTiming.measured(background: false, scope: "full", store: store) {
            try await timedQuery(host, label: "x", delayMs: 1)
        }
        XCTAssertTrue(store.load().isEmpty)
    }

    func testQueriesRunningInParallelAreAllRecorded() async throws {
        _ = try await QueryTiming.measured(background: true, scope: "full", store: store) {
            async let a = timedQuery(TimingFakeHost(), label: "a", delayMs: 40)
            async let b = timedQuery(TimingFakeHost(), label: "b", delayMs: 40)
            return try await a + b
        }
        let entry = try XCTUnwrap(store.load().last)
        XCTAssertEqual(Set(entry.samples.map(\.label)), ["a", "b"])
        // Overlapping: both started before either ended.
        XCTAssertLessThan(entry.samples.map(\.startMs).max()!, 40)
    }

    func testACancelledFetchIsSavedWithTheQueryMarkedCancelled() async throws {
        let host = TimingFakeHost()
        let started = expectation(description: "query started")
        host.onExecute = { _ in started.fulfill() }   // never calls back
        let slot = Slot<QueryContinuation<Int>>()
        let task = Task { () throws -> Int in
            try await QueryTiming.measured(background: true, scope: "narrow3", store: self.store) {
                try await cancellableQuery(on: host, label: "sleepWindowRHR.hr") { c in slot.set(c); c.run(timingQuery()) }
            }
        }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        _ = await task.result
        let entry = try XCTUnwrap(store.load().last)
        XCTAssertEqual(entry.outcome, "cancelled")
        XCTAssertEqual(entry.samples.map(\.status), ["cancelled"])
        XCTAssertEqual(host.stopped, 1)
    }

    func testTheStoreKeepsTheLastTenRuns() throws {
        for i in 0..<14 {
            store.append(QueryTimingEntry(date: Date(timeIntervalSince1970: Double(i)), scope: "full", totalMs: i, outcome: "ok", samples: []))
        }
        let all = store.load()
        XCTAssertEqual(all.count, 10)
        XCTAssertEqual(all.first?.totalMs, 4)
        XCTAssertEqual(all.last?.totalMs, 13)
    }

    func testDumpLinesGroupByLabelSlowestFirstAndMarkNotOk() {
        let e = QueryTimingEntry(date: Date(timeIntervalSince1970: 0), scope: "narrow3", totalMs: 24000, outcome: "cancelled", samples: [
            QuerySample(label: "dailySum:StepCount", startMs: 10, ms: 100, status: "ok"),
            QuerySample(label: "sleepWindowRHR.hr", startMs: 20, ms: 9000, status: "ok"),
            QuerySample(label: "sleepWindowRHR.hr", startMs: 9100, ms: 7000, status: "cancelled"),
        ])
        let lines = QueryTiming.lines(for: e, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(lines[0], "  ⏱ queries [narrow3] started 1970-01-01 00:00:00 GMT: total=24000 ms outcome=cancelled queries=3")
        XCTAssertEqual(lines[1], "      sleepWindowRHR.hr: 2x total=16000 ms max=9000 ms span=20…16100 ms notOk=1")
        XCTAssertEqual(lines[2], "      dailySum:StepCount: 1x total=100 ms max=100 ms span=10…110 ms")
    }

    func testTheLabelHelperDropsTheHealthKitPrefix() {
        XCTAssertEqual(QueryTiming.short(.heartRateVariabilitySDNN), "HeartRateVariabilitySDNN")
    }

    // Wiring: the manager measures a background fetch (and only a background fetch), through the real store.
    func testManagerRecordsBackgroundFetchesOnlyThroughTheSharedStore() async throws {
        let shared = UserDefaults(suiteName: SharedStore.appGroupID)
        let saved = shared?.data(forKey: QueryTimingStore.key)
        shared?.removeObject(forKey: QueryTimingStore.key)
        let m = HealthKitManager.shared
        defer {
            m.last28DaysFetchOperation = nil
            m.fetchPlanProvider = nil
            m.abandonInFlightLast28DaysFetch()
            if let saved { shared?.set(saved, forKey: QueryTimingStore.key) } else { shared?.removeObject(forKey: QueryTimingStore.key) }
        }
        let host = TimingFakeHost()
        m.fetchPlanProvider = { bg in bg ? FetchPlan(scope: .narrow(nights: 3), stored: []) : .full }
        m.last28DaysFetchOperation = {
            _ = try await timedQuery(host, label: "wired", delayMs: 5)
            return [ReadinessParityTests.point(day: 28, steps: 1)]
        }

        _ = try await m.fetchLast28DaysWithGeneration()                       // foreground
        XCTAssertTrue(QueryTimingStore.shared.load().isEmpty)
        _ = try await m.fetchLast28DaysWithGeneration(background: true)       // background
        let entry = try XCTUnwrap(QueryTimingStore.shared.load().last)
        XCTAssertEqual(entry.scope, "narrow3")
        XCTAssertEqual(entry.samples.map(\.label), ["wired"])
    }
}
