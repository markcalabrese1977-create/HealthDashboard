import XCTest
import HealthKit
@testable import HealthDashboard

// Commit 1 of the background-fetch work: queries that stop on cancellation (and resume exactly once),
// expiry that ends the run, no joining a fetch older than 45 s, no foreground-source refresh while
// backgrounded, and start markers for background runs.

// MARK: - Fake store

private final class FakeHost: HealthQueryHost, @unchecked Sendable {
    private let lock = NSLock()
    private var _executed = 0
    private var _stopped = 0
    var onExecute: (@Sendable (HKQuery) -> Void)?

    var executed: Int { lock.lock(); defer { lock.unlock() }; return _executed }
    var stopped: Int { lock.lock(); defer { lock.unlock() }; return _stopped }

    func execute(_ query: HKQuery) {
        lock.lock(); _executed += 1; lock.unlock()
        onExecute?(query)
    }
    func stop(_ query: HKQuery) {
        lock.lock(); _stopped += 1; lock.unlock()
    }
}

private func makeQuery() -> HKQuery {
    HKSampleQuery(sampleType: HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!,
                  predicate: nil, limit: 1, sortDescriptors: nil) { _, _, _ in }
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T?
    func set(_ x: T) { lock.lock(); v = x; lock.unlock() }
    func get() -> T? { lock.lock(); defer { lock.unlock() }; return v }
}

// MARK: - Query stop helper

final class CancellableQueryTests: XCTestCase {

    func testCompletedQueryResumesOnceAndIsNotStopped() async throws {
        let host = FakeHost()
        let box = Box<QueryContinuation<Int>>()
        host.onExecute = { _ in DispatchQueue.global().async { box.get()?.resume(returning: 7) } }
        let value: Int = try await cancellableQuery(on: host) { c in box.set(c); c.run(makeQuery()) }
        XCTAssertEqual(value, 7)
        XCTAssertEqual(box.get()?.resumeCount, 1)
        XCTAssertEqual(host.stopped, 0)
    }

    func testCancellationStopsAQueryThatNeverCallsBack() async {
        let host = FakeHost()
        let box = Box<QueryContinuation<Int>>()
        let started = expectation(description: "query started")
        host.onExecute = { _ in started.fulfill() }   // never calls back: a suspended process
        let task = Task { () throws -> Int in
            try await cancellableQuery(on: host) { c in box.set(c); c.run(makeQuery()) }
        }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        let result = await task.result
        guard case .failure(let error) = result else { return XCTFail("a cancelled query must not return a value") }
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(host.stopped, 1, "the query is stopped, not left running")
        XCTAssertEqual(box.get()?.resumeCount, 1)
    }

    func testCancelledBeforeTheQueryStartsNeverExecutesIt() async {
        let host = FakeHost()
        let gate = Box<Bool>()
        let task = Task { () throws -> Int in
            while gate.get() == nil { await Task.yield() }       // cancelled while waiting here
            return try await cancellableQuery(on: host) { c in c.run(makeQuery()) }
        }
        task.cancel()
        gate.set(true)
        let result = await task.result
        guard case .failure(let error) = result else { return XCTFail("expected cancellation") }
        XCTAssertTrue(error is CancellationError)
        XCTAssertEqual(host.executed, 0, "a query is not started for a task that is already cancelled")
        XCTAssertEqual(host.stopped, 0)
    }

    func testDuplicateAndLateCallbacksAreIgnored() async throws {
        let host = FakeHost()
        let box = Box<QueryContinuation<Int>>()
        host.onExecute = { _ in
            let c = box.get()!
            c.resume(returning: 1)
            c.resume(returning: 2)
            c.resume(throwing: CancellationError())
        }
        let value: Int = try await cancellableQuery(on: host) { c in box.set(c); c.run(makeQuery()) }
        XCTAssertEqual(value, 1)
        XCTAssertEqual(box.get()?.resumeCount, 1, "synchronous callback, then more callbacks: still one resume")
    }

    /// Many iterations of a result callback racing a cancellation, at varying offsets. A double resume of
    /// a CheckedContinuation traps, so surviving the loop is itself the main assertion; the per-iteration
    /// checks pin the rest: one resume, and stop iff the cancellation won after the query started.
    func testCallbackAndCancellationRacingResumeExactlyOnce() async {
        var succeeded = 0, cancelled = 0
        for i in 0..<4000 {
            let host = FakeHost()
            let box = Box<QueryContinuation<Int>>()
            host.onExecute = { _ in DispatchQueue.global().async { box.get()?.resume(returning: 1) } }
            let task = Task { () throws -> Int in
                try await cancellableQuery(on: host) { c in box.set(c); c.run(makeQuery()) }
            }
            switch i % 4 {
            case 0: break                                                       // cancel at once
            case 1: await Task.yield()
            case 2: try? await Task.sleep(nanoseconds: UInt64(i % 9) * 15_000)
            default: try? await Task.sleep(nanoseconds: UInt64(i % 5) * 60_000)
            }
            task.cancel()
            let result = await task.result
            let c = box.get()
            XCTAssertEqual(c?.resumeCount, 1, "iteration \(i): resumed exactly once")
            switch result {
            case .success(let v):
                succeeded += 1
                XCTAssertEqual(v, 1)
                XCTAssertEqual(host.stopped, 0, "iteration \(i): a finished query is never stopped")
            case .failure(let error):
                cancelled += 1
                XCTAssertTrue(error is CancellationError, "iteration \(i)")
                XCTAssertEqual(host.stopped, host.executed, "iteration \(i): stopped iff it had been started")
                XCTAssertLessThanOrEqual(host.stopped, 1)
            }
        }
        XCTAssertEqual(succeeded + cancelled, 4000)
        XCTAssertGreaterThan(succeeded, 0, "the race must go both ways, or it is not testing a race")
        XCTAssertGreaterThan(cancelled, 0)
    }
}

// MARK: - Expiry ends the run

private func points(_ marker: Double = 1) -> [DailyHealthPoint] { [ReadinessParityTests.point(day: 28, steps: marker)] }

/// Races `work` against a deadline so a hung test fails instead of hanging.
@MainActor
private func finishes<T: Sendable>(within seconds: Double, _ work: @escaping @MainActor () async -> T) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask { @MainActor in await work() }
        group.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return nil }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

@MainActor
final class ExpiryEndsTheRunTests: XCTestCase {

    private var abandons = 0
    private var applied = 0
    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedDurations: Data?
    private var savedMarkers: Data?

    override func setUp() {
        super.setUp()
        savedDurations = suite?.data(forKey: RefreshDurationLog.key)
        savedMarkers = suite?.data(forKey: RunMarkers.key)
        suite?.removeObject(forKey: RefreshDurationLog.key)
        suite?.removeObject(forKey: RunMarkers.key)
        abandons = 0
        applied = 0
    }

    override func tearDown() {
        if let savedDurations { suite?.set(savedDurations, forKey: RefreshDurationLog.key) }
        else { suite?.removeObject(forKey: RefreshDurationLog.key) }
        if let savedMarkers { suite?.set(savedMarkers, forKey: RunMarkers.key) }
        else { suite?.removeObject(forKey: RunMarkers.key) }
        super.tearDown()
    }

    private func controller(_ fake: FakeBackgroundProvider, timeout: TimeInterval = 45,
                            state: AppStateSnapshot = AppStateSnapshot(appState: "active", protectedDataAvailable: true)) -> RefreshController {
        RefreshController(timeoutSeconds: timeout, abandonInFlight: { [unowned self] in self.abandons += 1 },
                          backgroundWork: BackgroundWork(provider: fake), stateProvider: { state })
    }

    /// A fetch that never returns and ignores cancellation: the worst case (a suspended process).
    private static func neverReturns() async throws -> [DailyHealthPoint] {
        try await withCheckedThrowingContinuation { (_: CheckedContinuation<[DailyHealthPoint], Error>) in }
    }

    func testExpiryEndsARunWhoseFetchNeverReturnsWithoutWaitingForTheWatchdog() async throws {
        let fake = FakeBackgroundProvider()
        let c = controller(fake, timeout: 45)               // the 45 s watchdog must not be what ends it
        let run = Task { @MainActor in
            await c.run(source: .observer, fetch: { try await Self.neverReturns() }, apply: { _ in self.applied += 1 })
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(c.isRefreshing)

        fake.expire(100)

        let out = await finishes(within: 3) { await run.value }
        XCTAssertEqual(out, .expired, "expiry ends the run itself")
        XCTAssertEqual(abandons, 1, "the fetch is dropped once")
        XCTAssertEqual(applied, 0, "nothing is applied for an expired run")
        XCTAssertFalse(c.isRefreshing)
        XCTAssertNotNil(c.errorText)
        XCTAssertEqual(fake.ended, [100], "the assertion is ended exactly once")
        XCTAssertEqual(RefreshDurationLog.load().last?.outcome, "expired")

        // The next refresh starts clean.
        let next = await c.run(source: .userTap, fetch: { points(2) }, apply: { _ in self.applied += 1 })
        XCTAssertEqual(next, .applied)
        XCTAssertEqual(applied, 1)
    }

    func testAFetchThatFinishesBeforeExpiryIsNotExpired() async {
        let fake = FakeBackgroundProvider()
        let c = controller(fake)
        let out = await c.run(source: .userTap, fetch: { points() }, apply: { _ in self.applied += 1 })
        XCTAssertEqual(out, .applied)
        fake.expire(100)                                    // a late expiry after the run is a no-op
        XCTAssertEqual(abandons, 0)
        XCTAssertEqual(applied, 1)
    }

    func testABackgroundRunLeavesAMarkerUntilItFinishes() async throws {
        let fake = FakeBackgroundProvider()
        let c = controller(fake, state: AppStateSnapshot(appState: "background", protectedDataAvailable: true))
        let run = Task { @MainActor in
            await c.run(source: .foreground, fetch: { try await Self.neverReturns() }, apply: { _ in })
        }
        try await Task.sleep(nanoseconds: 50_000_000)

        let running = RunMarkers.unfinished(minAge: 0)
        XCTAssertEqual(running.count, 1, "a run that started in the background has a marker while it runs")
        XCTAssertEqual(running.first?.source, "foreground")
        XCTAssertEqual(running.first?.appState, "background")

        fake.expire(100)
        _ = await finishes(within: 3) { await run.value }
        XCTAssertTrue(RunMarkers.unfinished(minAge: 0).isEmpty, "finished runs leave no marker")
    }

    func testAForegroundRunLeavesNoMarker() async throws {
        let fake = FakeBackgroundProvider()
        let c = controller(fake)
        let run = Task { @MainActor in
            await c.run(source: .userTap, fetch: { try await Self.neverReturns() }, apply: { _ in })
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(RunMarkers.load().isEmpty)
        fake.expire(100)
        _ = await finishes(within: 3) { await run.value }
    }

    func testAnEarlyExitInTheBackgroundAlsoClearsItsMarker() async {
        let fake = FakeBackgroundProvider()
        let c = controller(fake, state: AppStateSnapshot(appState: "background", protectedDataAvailable: false))
        let out = await c.run(source: .foreground, fetch: { points() }, apply: { _ in })
        XCTAssertEqual(out, .protectedDataUnavailable)
        XCTAssertTrue(RunMarkers.load().isEmpty)
    }
}

// MARK: - Join age

@MainActor
final class FetchJoinAgeTests: XCTestCase {

    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }
    private actor Counter { private(set) var n = 0; func bump() { n += 1 } }

    override func tearDown() {
        let m = HealthKitManager.shared
        m.last28DaysFetchOperation = nil
        m.fetchClock = { Date() }
        m.abandonInFlightLast28DaysFetch()
        super.tearDown()
    }

    private func waitUntilStarted(_ c: Counter) async throws {
        var waited = 0
        while await c.n == 0 && waited < 400 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
    }

    func testAFetchOlderThanTheWatchdogIsAbandonedNotJoined() async throws {
        let m = HealthKitManager.shared
        let clock = Clock()
        m.fetchClock = { clock.now }
        let started = Counter()
        m.last28DaysFetchOperation = { await started.bump(); try await Task.sleep(nanoseconds: 60_000_000_000); return [] }

        let stuck = Task { @MainActor in try await m.fetchLast28DaysWithGeneration() }
        try await waitUntilStarted(started)

        clock.now = clock.now.addingTimeInterval(HealthKitManager.maxJoinAgeSeconds + 1)
        m.last28DaysFetchOperation = { points(2) }
        var joined: Bool?
        let fresh = try await m.fetchLast28DaysWithGeneration(didJoinExisting: { joined = $0 })

        XCTAssertEqual(joined, false, "a stuck fetch is not joined")
        XCTAssertEqual(fresh.points.last?.steps, 2, "a new fetch ran instead")
        let old = await stuck.result
        guard case .failure = old else { return XCTFail("the abandoned creator must not return data") }
    }

    func testAYoungFetchIsStillJoined() async throws {
        let m = HealthKitManager.shared
        let clock = Clock()
        m.fetchClock = { clock.now }
        let started = Counter()
        let gate = Box<CheckedContinuation<[DailyHealthPoint], Error>>()
        m.last28DaysFetchOperation = {
            await started.bump()
            return try await withCheckedThrowingContinuation { gate.set($0) }
        }
        let creator = Task { @MainActor in try await m.fetchLast28DaysWithGeneration() }
        try await waitUntilStarted(started)

        clock.now = clock.now.addingTimeInterval(HealthKitManager.maxJoinAgeSeconds - 1)
        var joined: Bool?
        let joiner = Task { @MainActor in try await m.fetchLast28DaysWithGeneration(didJoinExisting: { joined = $0 }) }
        try await Task.sleep(nanoseconds: 50_000_000)
        gate.get()?.resume(returning: points(3))

        let a = try await creator.value
        let b = try await joiner.value
        XCTAssertEqual(joined, true)
        XCTAssertEqual(a.generation, b.generation, "joiners share the creator's generation")
    }
}

// MARK: - Gate on app state

final class RefreshGateTests: XCTestCase {

    func testForegroundAndAutoLoopDoNotStartWhileBackgrounded() {
        XCTAssertFalse(RefreshGate.mayStart(source: .foreground, appState: "background"))
        XCTAssertFalse(RefreshGate.mayStart(source: .autoLoop, appState: "background"))
    }

    func testTheyStartWhenActiveOrInactive() {
        for state in ["active", "inactive"] {
            XCTAssertTrue(RefreshGate.mayStart(source: .foreground, appState: state), state)
            XCTAssertTrue(RefreshGate.mayStart(source: .autoLoop, appState: state), state)
        }
    }

    func testUserTapAndObserverAreNeverGatedHere() {
        for state in ["active", "inactive", "background"] {
            XCTAssertTrue(RefreshGate.mayStart(source: .userTap, appState: state), state)
            XCTAssertTrue(RefreshGate.mayStart(source: .observer, appState: state), state)
        }
    }
}

// MARK: - Start markers

final class RunMarkerTests: XCTestCase {

    private var defaults: UserDefaults!
    private let background = AppStateSnapshot(appState: "background", protectedDataAvailable: false)

    override func setUp() {
        super.setUp()
        let name = "test-run-markers-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)
    }

    func testBeginThenFinishLeavesNothing() {
        let id = RunMarkers.begin(source: "observer", state: background, defaults: defaults)
        XCTAssertEqual(RunMarkers.load(defaults: defaults).count, 1)
        RunMarkers.finish(id, defaults: defaults)
        XCTAssertTrue(RunMarkers.load(defaults: defaults).isEmpty)
    }

    func testFinishIsSafeForNilTwiceAndUnknownIds() {
        let id = RunMarkers.begin(source: "observer", state: background, defaults: defaults)
        RunMarkers.finish(nil, defaults: defaults)
        RunMarkers.finish("nope", defaults: defaults)
        RunMarkers.finish(id, defaults: defaults)
        RunMarkers.finish(id, defaults: defaults)
        XCTAssertTrue(RunMarkers.load(defaults: defaults).isEmpty)
    }

    func testAKilledRunIsListedOnceItIsOldEnoughToNotBeInProgress() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        RunMarkers.begin(source: "observer", state: background, now: now.addingTimeInterval(-300), defaults: defaults)
        RunMarkers.begin(source: "foreground", state: background, now: now.addingTimeInterval(-5), defaults: defaults)
        let unfinished = RunMarkers.unfinished(now: now, defaults: defaults)
        XCTAssertEqual(unfinished.map(\.source), ["observer"], "a 5 s old marker may just be a run in progress")
        let line = RunMarkers.line(unfinished[0], now: now)
        XCTAssertTrue(line.contains("started, never finished"))
        XCTAssertTrue(line.contains("source=observer"))
        XCTAssertTrue(line.contains("age=300 s"))
        XCTAssertTrue(line.contains("appState=background"))
        XCTAssertTrue(line.contains("protectedData=false"))
    }

    func testOldMarkersAreDroppedAndTheStoreIsCapped() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        RunMarkers.begin(source: "observer", state: background, now: now.addingTimeInterval(-8 * 24 * 3600), defaults: defaults)
        for i in 0..<30 {
            RunMarkers.begin(source: "s\(i)", state: background, now: now.addingTimeInterval(Double(-i)), defaults: defaults)
        }
        let all = RunMarkers.load(defaults: defaults)
        XCTAssertEqual(all.count, RunMarkers.capacity)
        XCTAssertFalse(all.contains { $0.source == "observer" }, "a marker over a week old is dropped on the next write")
    }

    /// Observer callbacks run concurrently (one leader, N joiners). Each begin/finish is a load-modify-save of
    /// one array, so without serialisation a begin that loaded before a finish saved writes the finished marker
    /// back: "started, never finished" for a run that completed.
    func testConcurrentJoinersAndALeaderLeaveNoDanglingMarkers() async {
        for _ in 0..<20 {
            defaults.removeObject(forKey: RunMarkers.key)
            let d = defaults!
            let state = background
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<9 { // 1 leader + 8 joiners, all start together and finish in any order
                    group.addTask {
                        let id = RunMarkers.begin(source: "observer", state: state, defaults: d)
                        await Task.yield()
                        RunMarkers.finish(id, defaults: d)
                    }
                }
            }
            XCTAssertTrue(RunMarkers.load(defaults: d).isEmpty,
                          "every started run clears its marker: \(RunMarkers.load(defaults: d).count) left")
        }
    }

    func testTheDumpListsUnfinishedRuns() {
        let shared = UserDefaults(suiteName: SharedStore.appGroupID)
        let saved = shared?.data(forKey: RunMarkers.key)
        defer { if let saved { shared?.set(saved, forKey: RunMarkers.key) } else { shared?.removeObject(forKey: RunMarkers.key) } }
        shared?.removeObject(forKey: RunMarkers.key)

        RunMarkers.begin(source: "observer", state: background, now: Date().addingTimeInterval(-600))
        let dump = RefreshDurationLog.dumpRefreshDurations()
        XCTAssertTrue(dump.contains("started, never finished: source=observer"), dump)
    }
}
