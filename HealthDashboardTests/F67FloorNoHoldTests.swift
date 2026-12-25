import XCTest
@testable import HealthDashboard

// F-67: a floor-only yellow (illnessFloor true: the verdict before the illness floor was green) does not
// hold the next raw-green day. The device shape: 12/24 floored yellow (recovery +4, cluster [rrUp10]),
// 12/25 raw green, held yellow as "origin=recovery" before this rule. Records with illnessFloor false or nil
// keep the hold exactly as before.
@MainActor
final class F67FloorNoHoldTests: XCTestCase {

    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedLog: Data?
    private var savedStore: Data?

    override func setUp() {
        super.setUp()
        savedLog = suite?.data(forKey: SharedStore.verdictLogKey)
        savedStore = suite?.data(forKey: SelfReportStore.key)
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        suite?.removeObject(forKey: SelfReportStore.key)
    }

    override func tearDown() {
        if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) } else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        if let savedStore { suite?.set(savedStore, forKey: SelfReportStore.key) } else { suite?.removeObject(forKey: SelfReportStore.key) }
        super.tearDown()
    }

    private func iso(daysAgo: Int) -> String {
        let cal = Calendar.current
        let d = cal.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// Yesterday's record as the engine writes it on a floored day: both raw truths yellow (the floor goes
    /// through the one verdictFor), `illnessFloor` as given.
    private func floored(_ dateISO: String, floor: Bool?, total: Int = 4) -> DailyVerdictRecord {
        DailyVerdictRecord(dateISO: dateISO, rawTotal: total, rawRecovery: total, rawTruth: .yellow,
                           rrUp10: true, rawRecoveryTruth: .yellow, illnessFloor: floor)
    }

    private func sickRecord(_ dateISO: String) -> DailyVerdictRecord {
        DailyVerdictRecord(dateISO: dateISO, rawTotal: -8, rawRecovery: -8, rawTruth: .red, sick: true, rawRecoveryTruth: .red)
    }

    private var greenToday: [DailyHealthPoint] {
        (1...27).map { ReadinessParityTests.point(day: $0) }
            + [ReadinessParityTests.point(day: 28, rhr: 59, hrv: 36, sleep: 9.0, inBed: 9.5, rr: 13.5)]
    }

    // MARK: engine gate

    /// The day after the floor ends: sick 4 days ago (inside yesterday's 3-day window, outside today's),
    /// yesterday floored, today raw green → displayed green, no hold copy.
    func testEngineDoesNotHoldTheDayAfterAFloorOnlyYellow() {
        SharedStore.appendVerdictLog(sickRecord(iso(daysAgo: 4)))
        SharedStore.appendVerdictLog(floored(iso(daysAgo: 1), floor: true))
        let r = ReadinessEngine.evaluate(history: greenToday, manual: .default)
        XCTAssertEqual(r.rawTruth, .green, "fixture: today raw green")
        XCTAssertNil(r.illnessFloor, "fixture: today is outside the carryover window")
        XCTAssertEqual(r.truth, .green, "a floor-only yellow yesterday has nothing to confirm")
        XCTAssertNotEqual(r.actionTitle, ReadinessHoldCopy.title)
        XCTAssertFalse(r.actionMessage.contains(ReadinessHoldCopy.message))
        XCTAssertNil(r.firstRunHold)
    }

    /// Guard: illnessFloor false (carryover evaluated, verdict already yellow before the floor) still holds.
    func testEngineStillHoldsWhenYesterdayFloorIsFalse() {
        SharedStore.appendVerdictLog(sickRecord(iso(daysAgo: 4)))
        SharedStore.appendVerdictLog(floored(iso(daysAgo: 1), floor: false, total: -4))
        let r = ReadinessEngine.evaluate(history: greenToday, manual: .default)
        XCTAssertEqual(r.rawTruth, .green)
        XCTAssertEqual(r.truth, .yellow)
    }

    /// Guard: illnessFloor nil (no carryover that day) still holds.
    func testEngineStillHoldsWhenYesterdayFloorIsNil() {
        SharedStore.appendVerdictLog(floored(iso(daysAgo: 1), floor: nil, total: -4))
        let r = ReadinessEngine.evaluate(history: greenToday, manual: .default)
        XCTAssertEqual(r.rawTruth, .green)
        XCTAssertEqual(r.truth, .yellow)
    }

    /// Guard: a floored yesterday changes nothing on a raw-yellow day.
    func testEngineRawYellowAfterFloorStaysYellow() {
        SharedStore.appendVerdictLog(floored(iso(daysAgo: 1), floor: true))
        let today = (1...27).map { ReadinessParityTests.point(day: $0) } + [ReadinessParityTests.point(day: 28, rhr: 70, hrv: 25)]
        let r = ReadinessEngine.evaluate(history: today, manual: .default)
        XCTAssertEqual(r.rawTruth, .yellow, "fixture: today raw yellow")
        XCTAssertEqual(r.truth, .yellow)
    }

    // MARK: DisplayedTruth.resolve and its two readers

    func testResolveDoesNotHoldAfterAFloorOnlyYellow() {
        XCTAssertEqual(DisplayedTruth.resolve(raw: .green, previous: floored("2026-12-24", floor: true)), .green)
    }

    func testResolveStillHoldsWhenFloorIsFalseOrNil() {
        XCTAssertEqual(DisplayedTruth.resolve(raw: .green, previous: floored("2026-12-24", floor: false)), .yellow)
        XCTAssertEqual(DisplayedTruth.resolve(raw: .green, previous: floored("2026-12-24", floor: nil)), .yellow)
    }

    func testResolveRawYellowAfterFloorStaysYellow() {
        XCTAssertEqual(DisplayedTruth.resolve(raw: .yellow, previous: floored("2026-12-24", floor: true)), .yellow)
    }

    /// The 12/24–12/25 week, read on 12/26: 12/25 scores green on the weekly card.
    func testWeeklyCardScores1225GreenAfterTheFloorDay() {
        let log = [sickRecord("2026-12-21"), floored("2026-12-24", floor: true),
                   DailyVerdictRecord(dateISO: "2026-12-25", rawTotal: 5, rawRecovery: 5, rawTruth: .green, rawRecoveryTruth: .green)]
        let week = WeeklyVerdicts.scores(days: ["2026-12-24", "2026-12-25"], todayISO: "2026-12-26",
                                         input: WeeklyVerdictInput(records: log, todayTruth: nil))
        XCTAssertEqual(week.scores, [WeeklyVerdicts.score(.yellow), WeeklyVerdicts.score(.green)])
    }

    private var log1225: [DailyVerdictRecord] {
        [sickRecord("2026-12-21"), floored("2026-12-24", floor: true),
         DailyVerdictRecord(dateISO: "2026-12-25", rawTotal: 5, rawRecovery: 5, rawTruth: .green, rawRecoveryTruth: .green)]
    }

    /// Self-report: the day's displayed truth from the log, and the dump's `latest=` value.
    func testSelfReportTruthsFor1225AreGreen() throws {
        let t = try XCTUnwrap(SelfReportReveal.truths(for: "2026-12-25", log: log1225))
        XCTAssertEqual(t.raw, .green)
        XCTAssertEqual(t.displayed, .green)
    }

    // MARK: stored settled verdict (guard)

    private var utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func date(_ iso: String, hour: Int, minute: Int = 0) -> Date {
        let p = iso.split(separator: "-").compactMap { Int($0) }
        return utc.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: hour, minute: minute))!
    }

    /// GUARD, cannot go red first: settle is already write-once (SelfReportStore.captureSettle returns early
    /// when settledAt is set). A day settled as displayed=yellow under the old rule keeps yellow after the
    /// rule change: a second settle call stores nothing, the label and the dump direction read the stored
    /// yellow, and only the dump's `latest=` value follows the new rule.
    func testSettledYellowIsNotRewrittenAfterTheRuleChange() throws {
        var stored = DailySelfReport()
        stored.morningReadiness = MorningReadiness.ready.rawValue
        stored.ratedAt = date("2026-12-25", hour: 6)
        stored.revealedDisplayed = "yellow"; stored.revealedRaw = "green"; stored.revealedTotal = 5
        stored.revealedAt = date("2026-12-25", hour: 6)
        stored.settledDisplayed = "yellow"; stored.settledRaw = "green"; stored.settledTotal = 5
        stored.settledAt = date("2026-12-25", hour: 11, minute: 5)
        suite?.set(try JSONEncoder().encode(["2026-12-25": stored]), forKey: SelfReportStore.key)

        XCTAssertFalse(SelfReportStore.captureSettle(now: date("2026-12-25", hour: 12), incomingDateISO: "2026-12-25",
                                                     logBefore: log1225, calendar: utc),
                       "settle is write-once")
        let r = try XCTUnwrap(SelfReportStore.load()["2026-12-25"])
        XCTAssertEqual(r.settledDisplayed, "yellow")
        XCTAssertEqual(r.settledRaw, "green")
        XCTAssertEqual(r.settledTotal, 5)
        XCTAssertEqual(r.revealedDisplayed, "yellow")

        XCTAssertEqual(SelfReportReveal.line(report: r, current: .green), "You: Ready · Dashboard: Yellow")
        let line = SelfReportReveal.dumpLine(dateISO: "2026-12-25", report: r, log: log1225, calendar: utc)
        XCTAssertTrue(line.contains("settled=[displayed=yellow raw=green total=5 at 11:05]"), line)
        XCTAssertTrue(line.contains("latest=[displayed=green raw=green total=5]"), line)
    }
}
