import XCTest
import os
@testable import HealthDashboard

// refresh-pipeline, commit A: background safety around the observer and UI fetches.

// MARK: - Observer completion handler

final class ObserverCompletionGateTests: XCTestCase {

    private final class Calls: @unchecked Sendable {
        private let n = OSAllocatedUnfairLock(initialState: 0)
        var count: Int { n.withLock { $0 } }
        func bump() { n.withLock { $0 += 1 } }
    }

    func testTimeoutConstantIsEightSeconds() {
        XCTAssertEqual(ObserverTuning.completionTimeoutSeconds, 8)
    }

    func testWorkFinishingFirstCompletesOnceAndTheTimeoutDoesNothing() async {
        let calls = Calls()
        let gate = ObserverCompletionGate { calls.bump() }
        gate.armTimeout(seconds: 0.1)
        gate.complete(.work)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(gate.completedBy, .work)
    }

    func testTimeoutCompletesWhenTheWorkNeverFinishes() async {
        let calls = Calls()
        let gate = ObserverCompletionGate { calls.bump() }
        gate.armTimeout(seconds: 0.05)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(calls.count, 1, "the handler is always called, even if the work hangs")
        XCTAssertEqual(gate.completedBy, .timeout)
        XCTAssertFalse(gate.complete(.work), "a late finish must not call the handler again")
        XCTAssertEqual(calls.count, 1)
    }

    func testEarlyExitAndErrorPathsCallTheHandlerOnce() {
        for reason in [ObserverCompletionGate.Reason.earlyExit, .error] {
            let calls = Calls()
            let gate = ObserverCompletionGate { calls.bump() }
            XCTAssertTrue(gate.complete(reason))
            XCTAssertFalse(gate.complete(.work))
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(gate.completedBy, reason)
        }
    }

    func testConcurrentCompletionsCallTheHandlerExactlyOnce() async {
        let calls = Calls()
        let gate = ObserverCompletionGate { calls.bump() }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<200 { group.addTask { gate.complete(.work) } }
        }
        XCTAssertEqual(calls.count, 1)
    }
}

// MARK: - Background task assertion

@MainActor
final class FakeBackgroundProvider: BackgroundTaskProviding {
    private(set) var begun: [String] = []
    private(set) var ended: [Int] = []
    private var expirations: [Int: @MainActor () -> Void] = [:]
    private var next = 100

    func begin(name: String, expiration: @escaping @MainActor () -> Void) -> Int {
        begun.append(name)
        let token = next
        next += 1
        expirations[token] = expiration
        return token
    }
    func end(_ token: Int) { ended.append(token) }
    func expire(_ token: Int) { expirations[token]?() }
}

@MainActor
final class BackgroundWorkTests: XCTestCase {

    func testBeginAndEndOnceEvenIfEndIsCalledTwice() {
        let fake = FakeBackgroundProvider()
        let work = BackgroundWork(provider: fake)
        let id = work.begin(name: "x")
        work.end(id)
        work.end(id)
        XCTAssertEqual(fake.begun, ["x"])
        XCTAssertEqual(fake.ended, [100])
    }

    func testExpiryRunsTheHandlerAndEndsTheTaskExactlyOnce() {
        let fake = FakeBackgroundProvider()
        let work = BackgroundWork(provider: fake)
        var expired = 0
        let id = work.begin(name: "x") { expired += 1 }

        fake.expire(100)
        XCTAssertEqual(expired, 1)
        XCTAssertEqual(fake.ended, [100], "the task is ended before the expiration handler returns")

        work.end(id)                                   // the work finishes after expiry
        fake.expire(100)                               // and a stray second expiry
        XCTAssertEqual(expired, 1)
        XCTAssertEqual(fake.ended, [100], "no double end")
    }

    func testCompletionBeforeExpiryMakesALaterExpiryANoOp() {
        let fake = FakeBackgroundProvider()
        let work = BackgroundWork(provider: fake)
        var expired = 0
        let id = work.begin(name: "x") { expired += 1 }
        work.end(id)
        fake.expire(100)
        XCTAssertEqual(expired, 0)
        XCTAssertEqual(fake.ended, [100])
    }
}

// MARK: - RefreshController: assertion, protected data, tags

private actor HangGate {
    private var cont: CheckedContinuation<[DailyHealthPoint], Error>?
    func wait() async throws -> [DailyHealthPoint] {
        try await withCheckedThrowingContinuation { cont = $0 }
    }
    func release() { cont?.resume(returning: []); cont = nil }
}

@MainActor
final class RefreshSafetyTests: XCTestCase {

    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedDurations: Data?
    private var fake: FakeBackgroundProvider!
    private var abandons = 0
    private var applied = 0

    override func setUp() {
        super.setUp()
        savedDurations = suite?.data(forKey: RefreshDurationLog.key)
        suite?.removeObject(forKey: RefreshDurationLog.key)
        fake = FakeBackgroundProvider()
        abandons = 0
        applied = 0
    }

    override func tearDown() {
        if let savedDurations { suite?.set(savedDurations, forKey: RefreshDurationLog.key) }
        else { suite?.removeObject(forKey: RefreshDurationLog.key) }
        super.tearDown()
    }

    private func controller(
        timeout: TimeInterval = 0.15,
        state: @escaping @MainActor () -> AppStateSnapshot = { AppStateSnapshot(appState: "active", protectedDataAvailable: true) }
    ) -> RefreshController {
        RefreshController(timeoutSeconds: timeout,
                          abandonInFlight: { [unowned self] in self.abandons += 1 },
                          backgroundWork: BackgroundWork(provider: fake),
                          stateProvider: state)
    }

    private func points() -> [DailyHealthPoint] { [ReadinessParityTests.point(day: 28)] }

    func testAssertionIsBegunAndEndedOnceOnSuccess() async {
        let c = controller()
        let out = await c.run(source: .userTap, fetch: { self.points() }, apply: { _ in self.applied += 1 })
        XCTAssertEqual(out, .applied)
        XCTAssertEqual(fake.begun, ["refresh"])
        XCTAssertEqual(fake.ended.count, 1)
    }

    func testAssertionIsEndedOnErrorAndOnTimeout() async {
        struct Boom: Error {}
        let failing = controller(timeout: 2)
        _ = await failing.run(source: .userTap, fetch: { throw Boom() }, apply: { _ in })
        XCTAssertEqual(fake.ended.count, 1)

        let hung = HangGate()
        let timing = controller()
        let out = await timing.run(source: .userTap, fetch: { try await hung.wait() }, apply: { _ in })
        XCTAssertEqual(out, .timedOut)
        XCTAssertEqual(fake.begun.count, 2)
        XCTAssertEqual(fake.ended.count, 2, "one end per begin")
        XCTAssertEqual(abandons, 1)
        await hung.release()
    }

    func testSystemExpiryAbandonsTheFetchAndEndsTheAssertionOnce() async {
        let hung = HangGate()
        let c = controller(timeout: 2)
        let run = Task { @MainActor in
            await c.run(source: .userTap, fetch: { try await hung.wait() }, apply: { _ in })
        }
        try? await Task.sleep(nanoseconds: 50_000_000)

        fake.expire(100)
        XCTAssertEqual(abandons, 1, "expiry drops the in-flight fetch")
        XCTAssertEqual(fake.ended, [100])

        await hung.release()
        _ = await run.value
        XCTAssertEqual(fake.ended, [100], "finishing after expiry must not end the task a second time")
    }

    func testProtectedDataUnavailableExitsEarlyAsItsOwnOutcome() async {
        let c = controller(state: { AppStateSnapshot(appState: "background", protectedDataAvailable: false) })
        var fetched = false
        let out = await c.run(source: .foreground, fetch: { fetched = true; return self.points() }, apply: { _ in self.applied += 1 })

        XCTAssertEqual(out, .protectedDataUnavailable)
        XCTAssertFalse(fetched, "no fetch while protected data is unavailable")
        XCTAssertEqual(applied, 0)
        XCTAssertFalse(c.isRefreshing)
        XCTAssertNil(c.errorText, "a locked-device exit shows no error")
        XCTAssertNil(c.refreshNote, "and no note")
        XCTAssertTrue(fake.begun.isEmpty, "no background assertion for an early exit")

        let entry = RefreshDurationLog.load().last
        XCTAssertEqual(entry?.outcome, "protectedDataUnavailable")
        XCTAssertEqual(entry?.protectedDataAtStart, false)
    }

    func testEntriesAreTaggedWithStateAtStartAndEnd() async {
        var calls = 0
        let c = controller(timeout: 2, state: {
            calls += 1
            return calls == 1
                ? AppStateSnapshot(appState: "active", protectedDataAvailable: true)
                : AppStateSnapshot(appState: "background", protectedDataAvailable: false)
        })
        _ = await c.run(source: .autoLoop, fetch: { self.points() }, apply: { _ in })

        let entry = RefreshDurationLog.load().last
        XCTAssertEqual(entry?.appStateStart, "active")
        XCTAssertEqual(entry?.appStateEnd, "background")
        XCTAssertEqual(entry?.protectedDataAtStart, true)
        XCTAssertEqual(entry?.protectedDataAtEnd, false)
    }
}

// MARK: - RefreshDurationLog tags and dump

@MainActor
final class RefreshDurationTagTests: XCTestCase {

    func testEntryWrittenBeforeTheTagsExistedStillDecodes() throws {
        let old = #"{"date":0,"ms":12,"outcome":"success","source":"userTap","joined":false}"#
        let e = try JSONDecoder().decode(RefreshDurationEntry.self, from: Data(old.utf8))
        XCTAssertEqual(e.ms, 12)
        XCTAssertNil(e.appStateStart)
        XCTAssertNil(e.protectedDataAtEnd)
    }

    func testTagsRoundTrip() throws {
        let e = RefreshDurationEntry(date: Date(timeIntervalSince1970: 1), ms: 5, outcome: "timeout",
                                     source: "observer", joined: true, appStateStart: "background",
                                     appStateEnd: "background", protectedDataAtStart: true, protectedDataAtEnd: false)
        let back = try JSONDecoder().decode(RefreshDurationEntry.self, from: JSONEncoder().encode(e))
        XCTAssertEqual(back, e)
    }

    private func entry(_ ms: Int, _ outcome: String = "success", start: String = "active", end: String = "active",
                       pdStart: Bool = true, pdEnd: Bool = true) -> RefreshDurationEntry {
        RefreshDurationEntry(date: Date(timeIntervalSince1970: Double(ms)), ms: ms, outcome: outcome,
                             source: "userTap", joined: false, appStateStart: start, appStateEnd: end,
                             protectedDataAtStart: pdStart, protectedDataAtEnd: pdEnd)
    }

    func testSummaryCountsProtectedDataExitsAndKeepsThemOutOfThePercentiles() {
        var entries = (1...8).map { entry($0 * 100) }
        entries.append(entry(0, "protectedDataUnavailable", start: "background", pdStart: false, pdEnd: false))
        entries.append(entry(0, "protectedDataUnavailable", start: "background", pdStart: false, pdEnd: false))
        entries.append(entry(900, "timeout", end: "background"))

        let s = RefreshDurationLog.summary(of: entries)
        XCTAssertEqual(s.count, 11)
        XCTAssertEqual(s.protectedDataUnavailable, 2)
        XCTAssertEqual(s.timeouts, 1)
        XCTAssertEqual(s.max, 900)
        XCTAssertEqual(s.p50, 500, "nine timed entries: 100...800 and 900; 0 ms exits are not in the percentiles")
        XCTAssertEqual(s.backgroundOrLocked, 3, "two locked exits plus the run that ended in the background")
    }

    func testInactiveIsNotCountedAsBackgroundOrLocked() {
        let entries = [
            entry(100, start: "inactive", end: "inactive"),                   // e.g. the permission sheet is up
            entry(100, start: "active", end: "background"),                   // counted
            entry(100, start: "background", end: "active"),                   // counted
            entry(100, pdEnd: false),                                         // counted: locked at the end
            entry(100),                                                       // active, unlocked: not counted
        ]
        XCTAssertEqual(RefreshDurationLog.summary(of: entries).backgroundOrLocked, 3,
                       "background at start, background at end and locked at end count; inactive and active do not")
    }

    func testDumpListsEveryRunOverTheWatchdogThreshold() {
        let key = RefreshDurationLog.key
        let suite = UserDefaults(suiteName: SharedStore.appGroupID)
        let saved = suite?.data(forKey: key)
        defer { if let saved { suite?.set(saved, forKey: key) } else { suite?.removeObject(forKey: key) } }
        suite?.removeObject(forKey: key)

        XCTAssertEqual(RefreshDurationLog.longRunThresholdMs, 45_000)
        RefreshDurationLog.record(entry(45_000))                              // not over
        RefreshDurationLog.record(entry(45_001, "timeout", start: "background", end: "background", pdStart: true, pdEnd: false))
        RefreshDurationLog.record(entry(612_000, "success", start: "active", end: "active"))
        let lines = RefreshDurationLog.dumpRefreshDurations().split(separator: "\n").map(String.init)

        XCTAssertEqual(lines.count, 4, "summary line, the two long runs, and the one background run")
        XCTAssertEqual(lines[1], "  ⏱ long: 45001 ms outcome=timeout source=userTap appState=background→background protectedData=true→false" + " at=\(RefreshDurationLog.timestamp(Date(timeIntervalSince1970: 45001)))")
        XCTAssertEqual(lines[2], "  ⏱ long: 612000 ms outcome=success source=userTap appState=active→active protectedData=true→true" + " at=\(RefreshDurationLog.timestamp(Date(timeIntervalSince1970: 612000)))")
        XCTAssertEqual(lines[3], "  ⏱ background: 45001 ms outcome=timeout source=userTap joined=false appState=background→background protectedData=true→false" + " at=\(RefreshDurationLog.timestamp(Date(timeIntervalSince1970: 45001)))")
    }

    func testDumpSummaryLineCarriesTheLocalDateAndTime() {
        let key = RefreshDurationLog.key
        let suite = UserDefaults(suiteName: SharedStore.appGroupID)
        let saved = suite?.data(forKey: key)
        defer { if let saved { suite?.set(saved, forKey: key) } else { suite?.removeObject(forKey: key) } }
        suite?.removeObject(forKey: key)

        let line = RefreshDurationLog.dumpRefreshDurations()
        let stamp = line.components(separatedBy: " at=").last ?? ""
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        let parsed = f.date(from: stamp)
        XCTAssertNotNil(parsed, "unparseable timestamp: \(stamp)")
        XCTAssertLessThan(abs(parsed?.timeIntervalSinceNow ?? 9999), 60)
    }

    func testObserverEntryKeepsCompletedByAndErrorAndPrintsThem() {
        var e = entry(900, "error", start: "background", end: "background")
        e.completedBy = "timeout"
        e.errorDescription = "HKError: Protected health data is inaccessible"
        XCTAssertEqual(RefreshDurationLog.line(e),
                       "⏱ refresh: 900 ms, outcome=error, source=userTap, joined=false completedBy=timeout error=HKError: Protected health data is inaccessible")
        XCTAssertTrue(RefreshDurationLog.backgroundLine(e).contains("completedBy=timeout error=HKError"))

        // Round trip through the ring buffer, and an old entry without the fields still decodes.
        let data = try! JSONEncoder().encode([e])
        XCTAssertEqual(try! JSONDecoder().decode([RefreshDurationEntry].self, from: data).first?.completedBy, "timeout")
        let old = #"[{"date":0,"ms":5,"outcome":"success","source":"userTap","joined":false}]"#.data(using: .utf8)!
        let decoded = try! JSONDecoder().decode([RefreshDurationEntry].self, from: old).first
        XCTAssertNil(decoded?.completedBy)
        XCTAssertNil(decoded?.errorDescription)
    }

    func testObserverErrorEntriesAreCountedAndKeptOutOfThePercentiles() {
        var err = entry(0, RefreshDurationLog.observerErrorOutcome)
        err.completedBy = "error"
        err.errorDescription = "HKError: boom"
        let s = RefreshDurationLog.summary(of: [entry(100), entry(300), err])
        XCTAssertEqual(s.observerErrors, 1)
        XCTAssertEqual(s.count, 3)
        XCTAssertEqual(s.p50, 100, "the 0 ms observer error is not a timed run")
        XCTAssertEqual(s.max, 300)
        XCTAssertEqual(RefreshDurationLog.line(err),
                       "⏱ refresh: 0 ms, outcome=observerError, source=userTap, joined=false completedBy=error error=HKError: boom")
    }

    func testDescribeIsOneLineAndBounded() {
        struct Boom: LocalizedError { var errorDescription: String? { String(repeating: "x\n", count: 300) } }
        let text = RefreshDurationLog.describe(Boom())
        XCTAssertFalse(text.contains("\n"))
        XCTAssertLessThanOrEqual(text.count, 201)
        XCTAssertTrue(text.hasPrefix("Boom: "))
    }

    func testDumpListsEveryBackgroundOrLockedRunWithItsFlags() {
        let key = RefreshDurationLog.key
        let suite = UserDefaults(suiteName: SharedStore.appGroupID)
        let saved = suite?.data(forKey: key)
        defer { if let saved { suite?.set(saved, forKey: key) } else { suite?.removeObject(forKey: key) } }
        suite?.removeObject(forKey: key)

        RefreshDurationLog.record(entry(120, start: "active", end: "active"))
        RefreshDurationLog.record(entry(300, start: "inactive", end: "inactive"))
        RefreshDurationLog.record(entry(210, start: "background", end: "active"))
        RefreshDurationLog.record(entry(0, "protectedDataUnavailable", start: "background", end: "background", pdStart: false, pdEnd: false))
        let lines = RefreshDurationLog.dumpRefreshDurations().split(separator: "\n").map(String.init)

        XCTAssertTrue(lines[0].contains("backgroundOrLocked=2"), lines[0])
        XCTAssertEqual(lines.count, 3, "summary plus one line per background-or-locked run (inactive and active are not listed)")
        XCTAssertEqual(lines[1], "  ⏱ background: 210 ms outcome=success source=userTap joined=false appState=background→active protectedData=true→true" + " at=\(RefreshDurationLog.timestamp(Date(timeIntervalSince1970: 210)))")
        XCTAssertEqual(lines[2], "  ⏱ background: 0 ms outcome=protectedDataUnavailable source=userTap joined=false appState=background→background protectedData=false→false" + " at=\(RefreshDurationLog.timestamp(Date(timeIntervalSince1970: 0)))")
    }

    func testDumpLineReportsTheProtectedDataExitCount() {
        let key = RefreshDurationLog.key
        let suite = UserDefaults(suiteName: SharedStore.appGroupID)
        let saved = suite?.data(forKey: key)
        defer { if let saved { suite?.set(saved, forKey: key) } else { suite?.removeObject(forKey: key) } }
        suite?.removeObject(forKey: key)

        RefreshDurationLog.record(entry(0, "protectedDataUnavailable", pdStart: false, pdEnd: false))
        RefreshDurationLog.record(entry(250))
        let line = RefreshDurationLog.dumpRefreshDurations()
        XCTAssertTrue(line.contains("protectedDataUnavailable=1"), line)
        XCTAssertTrue(line.contains("backgroundOrLocked=1"), line)
        XCTAssertTrue(line.contains("count=2"), line)
    }
}
