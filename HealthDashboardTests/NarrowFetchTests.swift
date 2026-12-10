import XCTest
@testable import HealthDashboard

// Commit 2: the narrow background fetch. Policy, merge and the per-night averaging, with parity tests:
// the narrow fetch merged with stored nights must equal what a full fetch produces, on fixtures.

private let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}()

private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, cal: Calendar = utc) -> Date {
    cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

private func iso(_ d: Date, _ cal: Calendar = utc) -> String { NarrowFetchPolicy.isoDay(d, calendar: cal) }

/// A stored history of the 28 days ending `endingBack` days before `now`'s day.
private func storedDays(now: Date, count: Int = 28, endingBack: Int = 0, skipping: Set<Int> = [],
                        cal: Calendar = utc) -> [DailyHealthPoint] {
    let today = cal.startOfDay(for: now)
    return (0..<count).compactMap { i -> DailyHealthPoint? in
        let back = endingBack + (count - 1 - i)
        guard !skipping.contains(back) else { return nil }
        let d = cal.date(byAdding: .day, value: -back, to: today)!
        return DailyHealthPoint(dayISO: iso(d, cal), restingHR: 60, hrvMS: 40, sleepHours: 7, sleepInBedHours: 7.5,
                                respiratoryRate: nil, spo2Pct: nil, wristTempDeltaC: nil, steps: nil,
                                activeEnergyKcal: nil, exerciseMinutes: nil, standHours: nil, workoutCount: 0,
                                workoutMinutes: 0, workoutEnergyKcal: 0)
    }
}

// MARK: - Policy

final class NarrowFetchPolicyTests: XCTestCase {

    private let now = date(2026, 12, 4, 6, 30)

    private func decide(background: Bool = true, stored: [DailyHealthPoint]? = nil, lastFull: Date?? = nil) -> FetchScope {
        NarrowFetchPolicy.decide(isBackground: background,
                                 stored: stored ?? storedDays(now: now, endingBack: 1),
                                 lastFullFetchAt: lastFull ?? now.addingTimeInterval(-3600),
                                 now: now, calendar: utc)
    }

    func testNarrowOnlyInTheBackground() {
        XCTAssertEqual(decide(background: true), .narrow(nights: 3))
        XCTAssertEqual(decide(background: false), .full, "a foreground fetch is always full")
    }

    func testNoRecordOfAFullFetchMeansFull() {
        XCTAssertEqual(NarrowFetchPolicy.decide(isBackground: true, stored: storedDays(now: now, endingBack: 1),
                                                lastFullFetchAt: nil, now: now, calendar: utc), .full)
    }

    func testAFullFetchOlderThan24HoursMeansFull() {
        XCTAssertEqual(decide(lastFull: .some(now.addingTimeInterval(-24 * 3600))), .narrow(nights: 3), "exactly 24 h is still allowed")
        XCTAssertEqual(decide(lastFull: .some(now.addingTimeInterval(-24 * 3600 - 1))), .full)
        XCTAssertEqual(decide(lastFull: .some(now.addingTimeInterval(-3 * 24 * 3600))), .full)
    }

    func testAFullFetchTimestampInTheFutureIsNotTrusted() {
        XCTAssertEqual(decide(lastFull: .some(now.addingTimeInterval(60))), .full)
    }

    func testMissingHistoryMeansFull() {
        XCTAssertEqual(decide(stored: []), .full)
    }

    func testShortHistoryMeansFull() {
        XCTAssertEqual(decide(stored: storedDays(now: now, count: 20, endingBack: 1)), .full)
    }

    func testAGapAnywhereInTheWindowMeansFull() {
        for gap in [1, 2, 10, 27] {
            XCTAssertEqual(decide(stored: storedDays(now: now, endingBack: 1, skipping: [gap])), .full, "gap at -\(gap)")
        }
    }

    func testHistoryThatDoesNotReachYesterdayMeansFull() {
        XCTAssertEqual(decide(stored: storedDays(now: now, endingBack: 2)), .full)
    }

    func testHistoryWithOrWithoutTodayBothQualify() {
        XCTAssertEqual(decide(stored: storedDays(now: now, endingBack: 0)), .narrow(nights: 3))
        XCTAssertEqual(decide(stored: storedDays(now: now, endingBack: 1)), .narrow(nights: 3))
    }

    func testRecentNightsEndWithTodayAndCrossMonthAndDSTBoundaries() {
        XCTAssertEqual(NarrowFetchPolicy.recentNights(now: date(2026, 12, 4, 6, 30), calendar: utc),
                       ["2026-12-02", "2026-12-03", "2026-12-04"])
        XCTAssertEqual(NarrowFetchPolicy.recentNights(now: date(2026, 3, 1, 1), calendar: utc),
                       ["2026-02-27", "2026-02-28", "2026-03-01"])

        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!      // DST ends 2026-11-01
        let afterDST = date(2026, 11, 2, 7, cal: ny)
        XCTAssertEqual(NarrowFetchPolicy.recentNights(now: afterDST, calendar: ny),
                       ["2026-10-31", "2026-11-01", "2026-11-02"])
        XCTAssertEqual(NarrowFetchPolicy.decide(isBackground: true,
                                                stored: storedDays(now: afterDST, endingBack: 1, cal: ny),
                                                lastFullFetchAt: afterDST.addingTimeInterval(-3600),
                                                now: afterDST, calendar: ny), .narrow(nights: 3))
    }

    func testFullFetchClockRoundTrips() {
        let defaults = UserDefaults(suiteName: "test-full-fetch-\(UUID().uuidString)")
        XCTAssertNil(FullFetchClock.last(defaults: defaults))
        FullFetchClock.mark(Date(timeIntervalSince1970: 1_800_000_000), defaults: defaults)
        XCTAssertEqual(FullFetchClock.last(defaults: defaults), Date(timeIntervalSince1970: 1_800_000_000))
    }
}

// MARK: - Parity: narrow + stored == full

/// One synthetic month of raw samples shaped like the fetch's: per night, asleep intervals (noon->noon
/// bucketed by wake day) and a raw signal sample every 10 minutes while asleep plus some while awake.
private struct Fixture {
    let now: Date
    var merged: [String: [(Date, Date)]] = [:]
    var samples: [(start: Date, value: Double)] = []

    /// `voidNights`: nights (days back from today) with asleep intervals but no signal samples at all.
    init(now: Date, signalSeed: Double, voidNights: Set<Int> = []) {
        self.now = now
        let today = utc.startOfDay(for: now)
        for back in 0..<28 {
            let wake = utc.date(byAdding: .day, value: -back, to: today)!
            // asleep 23:00 the evening before -> 06:30 wake day, with a short awake gap at 03:00-03:20
            let fellAsleep = utc.date(byAdding: .hour, value: -1, to: wake)!
            let stirred = utc.date(byAdding: .minute, value: 3 * 60, to: wake)!
            let back2 = utc.date(byAdding: .minute, value: 3 * 60 + 20, to: wake)!
            let woke = utc.date(byAdding: .minute, value: 6 * 60 + 30, to: wake)!
            merged[iso(wake)] = [(fellAsleep, stirred), (back2, woke)]

            guard !voidNights.contains(back) else { continue }
            var t = fellAsleep
            var k = 0
            while t < woke {
                // an awake gap sample (not inside any interval) must be ignored by the averaging
                let inGap = t >= stirred && t < back2
                let v = signalSeed + Double((back * 7 + k * 3) % 23) * 0.37 + (inGap ? 100 : 0)
                samples.append((t, v))
                t = utc.date(byAdding: .minute, value: 10, to: t)!
                k += 1
            }
            // a daytime sample (belongs to the next window) that no interval contains
            samples.append((utc.date(byAdding: .hour, value: 15, to: wake)!, signalSeed + 55))
        }
        samples.sort { $0.start < $1.start }                       // the queries sort ascending
    }

    var signalStart: Date { utc.startOfDay(for: utc.date(byAdding: .day, value: -3, to: now)!) }

    func full() -> [String: Double] {
        SleepWindowAveraging.averageByNight(samples: samples, mergedAsleepByDay: merged, calendar: utc).averages
    }

    func narrow() -> [String: Double] {
        let subset = samples.filter { $0.start >= signalStart }
        return SleepWindowAveraging.averageByNight(samples: subset, mergedAsleepByDay: merged, calendar: utc).averages
    }

    var days: [String] {
        let start = utc.date(byAdding: .day, value: -27, to: utc.startOfDay(for: now))!
        return (0..<28).map { iso(utc.date(byAdding: .day, value: $0, to: start)!) }
    }

    /// Stored points as an earlier full fetch left them: `dict` per night in the sleep-window fields.
    func stored(rhr: [String: Double], hrv: [String: Double]) -> [DailyHealthPoint] {
        days.map { d in
            var p = DailyHealthPoint(dayISO: d, restingHR: rhr[d], hrvMS: hrv[d], sleepHours: 7, sleepInBedHours: 7.5,
                                     respiratoryRate: nil, spo2Pct: nil, wristTempDeltaC: nil, steps: nil,
                                     activeEnergyKcal: nil, exerciseMinutes: nil, standHours: nil, workoutCount: 0,
                                     workoutMinutes: 0, workoutEnergyKcal: 0)
            p.sleepWindowRHR = rhr[d]
            p.sleepWindowHRV = hrv[d]
            return p
        }
    }
}

final class NarrowFetchParityTests: XCTestCase {

    private let now = date(2026, 12, 4, 7, 15)
    private var recent: Set<String> { Set(NarrowFetchPolicy.recentNights(now: now, calendar: utc)) }

    private func mergedRHR(_ f: Fixture, stored: [DailyHealthPoint]) -> [String: Double] {
        NarrowFetchPolicy.merged(narrow: f.narrow(), stored: stored, field: { $0.sleepWindowRHR },
                                 recentNights: recent, windowDays: f.days)
    }

    func testTheFixtureIsNotTrivial() {
        let f = Fixture(now: now, signalSeed: 52)
        XCTAssertEqual(f.full().count, 28)
        let narrow = f.narrow()
        XCTAssertLessThan(narrow.count, f.full().count, "the narrow window covers fewer nights")
        XCTAssertNotEqual(narrow[iso(utc.date(byAdding: .day, value: -3, to: utc.startOfDay(for: now))!)],
                          f.full()[iso(utc.date(byAdding: .day, value: -3, to: utc.startOfDay(for: now))!)],
                          "the night at the edge of the narrow window is partial there, so it must come from storage")
    }

    func testMergedEqualsFullWhenStoredIsFromAnEarlierFullFetch() {
        let f = Fixture(now: now, signalSeed: 52)
        let g = Fixture(now: now, signalSeed: 31)        // a second signal (HRV) over the same nights
        let stored = f.stored(rhr: f.full(), hrv: g.full())
        XCTAssertEqual(mergedRHR(f, stored: stored), f.full(), "RHR: merged == full, every night, bit for bit")
        let hrv = NarrowFetchPolicy.merged(narrow: g.narrow(), stored: stored, field: { $0.sleepWindowHRV },
                                           recentNights: recent, windowDays: g.days)
        XCTAssertEqual(hrv, g.full(), "HRV: merged == full")
    }

    func testRecentNightsComeFromTheNewFetchNotFromStorage() {
        let f = Fixture(now: now, signalSeed: 52)
        var staleRHR = f.full()
        for night in recent { staleRHR[night] = 99 }     // stored recent nights are out of date
        let stored = f.stored(rhr: staleRHR, hrv: [:])
        XCTAssertEqual(mergedRHR(f, stored: stored), f.full(), "last 3 nights are re-read, so stale storage there is replaced")
    }

    func testARecentNightThatNowHasNoDataIsDroppedLikeAFullFetch() {
        let f = Fixture(now: now, signalSeed: 52, voidNights: [0])
        var storedRHR = f.full()
        storedRHR[iso(utc.startOfDay(for: now))] = 58    // an earlier fetch had a value for today
        XCTAssertNil(f.full()[iso(utc.startOfDay(for: now))])
        XCTAssertEqual(mergedRHR(f, stored: f.stored(rhr: storedRHR, hrv: [:])), f.full())
    }

    func testANightWithNoStoredOrFetchedValueStaysAbsent() {
        let f = Fixture(now: now, signalSeed: 52, voidNights: [10, 20])
        XCTAssertEqual(f.full().count, 26)
        XCTAssertEqual(mergedRHR(f, stored: f.stored(rhr: f.full(), hrv: [:])), f.full())
    }

    func testNightsOlderThanTheWindowAreNotInvented() {
        let f = Fixture(now: now, signalSeed: 52)
        var stored = f.stored(rhr: f.full(), hrv: [:])
        var extra = Fixture(now: date(2026, 1, 1, 7), signalSeed: 50).stored(rhr: ["2026-01-01": 77], hrv: [:])
            .first { $0.dayISO == "2026-01-01" }!
        extra.sleepWindowRHR = 77
        stored.append(extra)
        XCTAssertEqual(mergedRHR(f, stored: stored), f.full(), "only the 28 window days are produced")
    }

    func testAnOlderNightRevisedSinceTheLastFullFetchIsNotPickedUpUntilTheNextFullFetch() {
        // Documents the trade-off: nights older than 3 are reused from storage. A full fetch corrects them.
        let f = Fixture(now: now, signalSeed: 52)
        var oldStored = f.full()
        let revised = iso(utc.date(byAdding: .day, value: -9, to: utc.startOfDay(for: now))!)
        oldStored[revised] = 1                           // storage still has the pre-revision value
        let merged = mergedRHR(f, stored: f.stored(rhr: oldStored, hrv: [:]))
        XCTAssertEqual(merged[revised], 1)
        XCTAssertNotEqual(merged, f.full())
        // ...and a full fetch (what the 24 h rule forces) is the same function with no reuse:
        XCTAssertEqual(f.full()[revised], f.full()[revised])
        XCTAssertNotEqual(f.full()[revised], 1)
    }

    func testSampleOrderPreservingSubsetsGiveBitIdenticalAverages() {
        // The reason the merge can promise equality: same samples, same order, same sums.
        for seed in [40.0, 52.5, 61.25] {
            let f = Fixture(now: now, signalSeed: seed)
            let full = f.full(), narrow = f.narrow()
            for night in recent { XCTAssertEqual(narrow[night], full[night], "seed \(seed) night \(night)") }
        }
    }
}

// MARK: - Averaging helper

final class SleepWindowAveragingTests: XCTestCase {

    func testWindowStartAndLabelFollowTheNoonToNoonConvention() {
        let cal = utc
        // 02:00 on Dec 4 is in the window that began at noon Dec 3; its wake-day label is Dec 4.
        let ws = SleepWindowAveraging.windowStart(for: date(2026, 12, 4, 2), calendar: cal)
        XCTAssertEqual(ws, date(2026, 12, 3, 12))
        XCTAssertEqual(SleepWindowAveraging.labelISO(for: ws, calendar: cal), "2026-12-04")
        // 13:00 on Dec 4 starts the window labelled Dec 5.
        let ws2 = SleepWindowAveraging.windowStart(for: date(2026, 12, 4, 13), calendar: cal)
        XCTAssertEqual(SleepWindowAveraging.labelISO(for: ws2, calendar: cal), "2026-12-05")
    }

    func testOnlySamplesInsideAsleepIntervalsAreAveraged() {
        let intervals: [String: [(Date, Date)]] = ["2026-12-04": [(date(2026, 12, 3, 23), date(2026, 12, 4, 3))]]
        let samples: [(start: Date, value: Double)] = [
            (date(2026, 12, 3, 22, 59), 1000),   // before falling asleep
            (date(2026, 12, 3, 23), 50),          // at the start: included
            (date(2026, 12, 4, 1), 60),
            (date(2026, 12, 4, 3), 2000),         // at the end: excluded (end exclusive)
        ]
        let r = SleepWindowAveraging.averageByNight(samples: samples, mergedAsleepByDay: intervals, calendar: utc)
        XCTAssertEqual(r.averages, ["2026-12-04": 55])
        XCTAssertEqual(r.counts, ["2026-12-04": 2])
    }

    func testNightsWithoutIntervalsAreSkipped() {
        let r = SleepWindowAveraging.averageByNight(samples: [(date(2026, 12, 4, 1), 50)],
                                                    mergedAsleepByDay: [:], calendar: utc)
        XCTAssertTrue(r.averages.isEmpty)
    }
}

// MARK: - Wiring in the manager

@MainActor
final class NarrowFetchWiringTests: XCTestCase {

    private actor Counter { private(set) var n = 0; func bump() { n += 1 } }
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var conts: [CheckedContinuation<[DailyHealthPoint], Error>] = []
        func park() async throws -> [DailyHealthPoint] {
            try await withCheckedThrowingContinuation { c in lock.lock(); conts.append(c); lock.unlock() }
        }
        /// Releases every parked fetch.
        func releaseAll(_ p: [DailyHealthPoint]) {
            lock.lock(); let all = conts; conts = []; lock.unlock()
            all.forEach { $0.resume(returning: p) }
        }
    }

    override func tearDown() {
        let m = HealthKitManager.shared
        m.last28DaysFetchOperation = nil
        m.fetchPlanProvider = nil
        m.abandonInFlightLast28DaysFetch()
        super.tearDown()
    }

    private nonisolated func pts(_ n: Double) -> [DailyHealthPoint] { [ReadinessParityTests.point(day: 28, steps: n)] }

    func testTheBackgroundFlagReachesTheScopeDecisionAndForegroundIsFull() async throws {
        let m = HealthKitManager.shared
        var seen: [Bool] = []
        m.fetchPlanProvider = { bg in seen.append(bg); return bg ? FetchPlan(scope: .narrow(nights: 3), stored: []) : .full }
        m.last28DaysFetchOperation = { [ReadinessParityTests.point(day: 28, steps: 1)] }

        _ = try await m.fetchLast28DaysWithGeneration(background: true)
        XCTAssertEqual(m.lastStartedScope, .narrow(nights: 3))
        _ = try await m.fetchLast28DaysWithGeneration()
        XCTAssertEqual(m.lastStartedScope, .full)
        XCTAssertEqual(seen, [true, false])
    }

    func testAFullCallerDoesNotJoinANarrowFetchButANarrowCallerJoinsEither() async throws {
        let m = HealthKitManager.shared
        let started = Counter()
        let gate = Gate()
        m.fetchPlanProvider = { bg in bg ? FetchPlan(scope: .narrow(nights: 3), stored: []) : .full }
        m.last28DaysFetchOperation = { await started.bump(); return try await gate.park() }

        let narrowCreator = Task { @MainActor in try await m.fetchLast28DaysWithGeneration(background: true) }
        while await started.n == 0 { try await Task.sleep(nanoseconds: 5_000_000) }

        var narrowJoined: Bool?
        let narrowJoiner = Task { @MainActor in
            try await m.fetchLast28DaysWithGeneration(didJoinExisting: { narrowJoined = $0 }, background: true)
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(narrowJoined, true, "a narrow caller takes the narrow fetch in flight")

        // The full caller starts its own fetch (an immediate one) instead of joining the parked narrow one.
        m.last28DaysFetchOperation = { [ReadinessParityTests.point(day: 28, steps: 9)] }
        var fullJoined: Bool?
        let full = try await m.fetchLast28DaysWithGeneration(didJoinExisting: { fullJoined = $0 }, background: false)
        XCTAssertEqual(fullJoined, false, "a full caller does not join a narrow fetch")
        XCTAssertEqual(full.points.last?.steps, 9)

        gate.releaseAll(pts(1))
        // The full fetch completed after the narrow one started, so the narrow result is discarded.
        for t in [narrowCreator, narrowJoiner] {
            guard case .failure(let e) = await t.result else { return XCTFail("narrow result must be discarded") }
            XCTAssertEqual(e as? HealthKitManager.FetchError, .supersededByFullFetch)
        }
    }

    // A narrow result is discarded (not ingested) if a full fetch completed after the narrow one started.
    func testNarrowResultIsDiscardedWhenAFullFetchCompletesAfterItStarted() async throws {
        let m = HealthKitManager.shared
        let started = Counter()
        let narrowGate = Gate()
        m.fetchPlanProvider = { bg in bg ? FetchPlan(scope: .narrow(nights: 3), stored: []) : .full }
        m.last28DaysFetchOperation = { await started.bump(); return try await narrowGate.park() }

        let narrow = Task { @MainActor in try await m.fetchLast28DaysWithGeneration(background: true) }
        while await started.n == 0 { try await Task.sleep(nanoseconds: 5_000_000) }

        // A full fetch starts (it does not join the narrow one) and completes first.
        m.last28DaysFetchOperation = { [ReadinessParityTests.point(day: 28, steps: 9)] }
        let full = try await m.fetchLast28DaysWithGeneration(background: false)
        XCTAssertEqual(full.points.last?.steps, 9)

        narrowGate.releaseAll([ReadinessParityTests.point(day: 28, steps: 1)])
        let result = await narrow.result
        guard case .failure(let error) = result else { return XCTFail("the narrow result must not be returned for ingest") }
        XCTAssertEqual(error as? HealthKitManager.FetchError, .supersededByFullFetch)
    }

    func testANarrowResultIsKeptWhenNoFullFetchCompletedAfterItStarted() async throws {
        let m = HealthKitManager.shared
        m.fetchPlanProvider = { bg in bg ? FetchPlan(scope: .narrow(nights: 3), stored: []) : .full }

        // A full fetch that finished BEFORE the narrow one started does not discard it.
        m.last28DaysFetchOperation = { [ReadinessParityTests.point(day: 28, steps: 9)] }
        _ = try await m.fetchLast28DaysWithGeneration(background: false)

        m.last28DaysFetchOperation = { [ReadinessParityTests.point(day: 28, steps: 1)] }
        let narrow = try await m.fetchLast28DaysWithGeneration(background: true)
        XCTAssertEqual(narrow.points.last?.steps, 1)
        XCTAssertEqual(m.lastStartedScope, .narrow(nights: 3))
    }

    func testAJoinerOfADiscardedNarrowFetchIsDiscardedToo() async throws {
        let m = HealthKitManager.shared
        let started = Counter()
        let narrowGate = Gate()
        m.fetchPlanProvider = { bg in bg ? FetchPlan(scope: .narrow(nights: 3), stored: []) : .full }
        m.last28DaysFetchOperation = { await started.bump(); return try await narrowGate.park() }
        let creator = Task { @MainActor in try await m.fetchLast28DaysWithGeneration(background: true) }
        while await started.n == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        let joiner = Task { @MainActor in try await m.fetchLast28DaysWithGeneration(background: true) }
        try await Task.sleep(nanoseconds: 30_000_000)

        m.last28DaysFetchOperation = { [ReadinessParityTests.point(day: 28, steps: 9)] }
        _ = try await m.fetchLast28DaysWithGeneration(background: false)
        narrowGate.releaseAll([ReadinessParityTests.point(day: 28, steps: 1)])

        for t in [creator, joiner] {
            guard case .failure(let e) = await t.result else { return XCTFail("must be discarded") }
            XCTAssertEqual(e as? HealthKitManager.FetchError, .supersededByFullFetch)
        }
    }
}
