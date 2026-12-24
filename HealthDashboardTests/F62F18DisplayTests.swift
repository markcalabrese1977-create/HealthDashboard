import XCTest
@testable import HealthDashboard

// F-62 (efficiency gap explained by recorded awake time), F-64 (efficiency "Today's context" wording),
// F-63 (dot per night on the detail chart) and F-18 (no hold for a mid-history gap; own label on first run).
final class F62F18DisplayTests: XCTestCase {

    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedLog: Data?

    override func setUp() {
        super.setUp()
        savedLog = suite?.data(forKey: SharedStore.verdictLogKey)
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
    }

    override func tearDown() {
        if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) }
        else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        super.tearDown()
    }

    // MARK: F-62

    private func night(asleep: Double, inBed: Double, awake: Double?) -> DailyHealthPoint {
        var p = ReadinessParityTests.point(day: 28, sleep: asleep, inBed: inBed)
        p.sleepAwakeMinutes = awake
        return p
    }

    /// 2026-12-23: in bed 2.01 h longer than asleep, 120.7 min of awake samples.
    func testThe1223ShapeKeepsEfficiency() throws {
        let p = night(asleep: 6.4, inBed: 8.41, awake: 120.7)
        let e = try XCTUnwrap(EfficiencySeries.perNight([p])[0], "series")
        XCTAssertEqual(e, 6.4 / 8.41, accuracy: 1e-9)
        XCTAssertNotNil(HealthMetric.sleepEfficiency.values(from: [p])[0], "detail chart")

        let history = (1...27).map { ReadinessParityTests.point(day: $0) } + [p]
        let r = ReadinessEngine.evaluate(history: history, manual: .default)
        XCTAssertEqual(try XCTUnwrap(r.effCur, "engine"), 6.4 / 8.41, accuracy: 1e-9)
    }

    func testA25HourGapWithNoAwakeSamplesIsStillNil() {
        XCTAssertNil(EfficiencySeries.perNight([night(asleep: 6.0, inBed: 8.5, awake: nil)])[0])
        XCTAssertNil(EfficiencySeries.perNight([night(asleep: 6.0, inBed: 8.5, awake: 0)])[0])
    }

    /// Owner decision 2026-12-24: the rule is (inBed − asleep) − awake/60 ≤ effMaxGapHours, so 40 awake minutes
    /// leave a 3.0 h gap at 2.33 h (rejected) and a 2.5 h gap at 1.83 h (kept).
    func testAwakeMinutesThatLeaveMoreThanTheLimitUnexplainedAreStillNil() {
        XCTAssertNil(EfficiencySeries.perNight([night(asleep: 6.0, inBed: 9.0, awake: 40)])[0])
    }

    func testA25HourGapWith40AwakeMinutesIsKeptUnderTheRule() {
        XCTAssertNotNil(EfficiencySeries.perNight([night(asleep: 6.0, inBed: 8.5, awake: 40)])[0])
    }

    // MARK: F-64

    private func efficiencyText(cur: Double, base: Double) -> String {
        var r = ReadinessResult.empty
        r.effCur = cur; r.effBase = base; r.effDelta = cur - base
        let d = MetricPresentation.sleepEfficiency(result: r)
        return MetricDetailText.interpretation(metric: .sleepEfficiency, display: d,
                                               formatBaseline: d.baselineValue.map { HealthMetric.sleepEfficiency.formatValue($0) })
    }

    func testEfficiencyContextWording() {
        XCTAssertEqual(efficiencyText(cur: 0.87, base: 0.91),
                       "Sleep Efficiency is 4 pp below your 28-day norm of 91%. It is shown for reference and does not count toward readiness.")
        XCTAssertEqual(efficiencyText(cur: 0.94, base: 0.91),
                       "Sleep Efficiency is 3 pp above your 28-day norm of 91%. It is shown for reference and does not count toward readiness.")
    }

    // MARK: F-63

    func testDetailScreenAsksForPointDots() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let src = try String(contentsOf: root.appendingPathComponent("HealthDashboard/Health/MetricDetailView.swift"), encoding: .utf8)
        XCTAssertTrue(src.contains("pointDots: true"), "MetricDetailView's Sparkline must pass pointDots: true")
    }

    // MARK: F-18

    private func iso(daysAgo: Int) -> String {
        let d = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    private func record(daysAgo: Int, raw: ReadinessStatus, recovery: ReadinessStatus) -> DailyVerdictRecord {
        DailyVerdictRecord(dateISO: iso(daysAgo: daysAgo), rawTotal: 0, rawRecovery: 0, rawTruth: raw, rawRecoveryTruth: recovery)
    }

    /// A raw-green, push-eligible day (the control below proves push is allowed when yesterday is green).
    private func evaluateGreenDay(seed: [DailyVerdictRecord]) -> ReadinessResult {
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        for r in seed { SharedStore.appendVerdictLog(r) }
        let today = ReadinessParityTests.point(day: 28, rhr: 59, hrv: 36, sleep: 9.0, inBed: 9.5, rr: 13.5)
        let history = (1...27).map { ReadinessParityTests.point(day: $0) } + [today]
        return ReadinessEngine.evaluate(history: history, manual: .default)
    }

    func testControl_greenYesterdayAllowsPush() {
        let r = evaluateGreenDay(seed: [record(daysAgo: 1, raw: .green, recovery: .green)])
        XCTAssertEqual(r.truth, .green)
        XCTAssertTrue(r.canPushKeyLift)
    }

    func testMidHistoryGapWithRawGreenShowsGreenAndAllowsPush() {
        let r = evaluateGreenDay(seed: [record(daysAgo: 3, raw: .green, recovery: .green),
                                        record(daysAgo: 2, raw: .yellow, recovery: .yellow)])
        XCTAssertEqual(r.rawTruth, .green)
        XCTAssertEqual(r.truth, .green, "no record yesterday, but earlier history: no hold")
        XCTAssertTrue(r.canPushKeyLift)
        XCTAssertNil(DivergenceReason.make(result: r, manual: .default))
    }

    func testMidHistoryGapResolvesGreenFromTheLog() throws {
        let log = [record(daysAgo: 3, raw: .green, recovery: .green), record(daysAgo: 0, raw: .green, recovery: .green)]
        XCTAssertEqual(try XCTUnwrap(SelfReportReveal.truths(for: iso(daysAgo: 0), log: log)).displayed, .green)
        let week = WeeklyVerdicts.scores(days: [iso(daysAgo: 0)], todayISO: iso(daysAgo: -1),
                                         input: WeeklyVerdictInput(records: log, todayTruth: nil))
        XCTAssertEqual(week.scores, [WeeklyVerdicts.score(.green)])
    }

    func testFirstRunStillHoldsWithItsOwnLabel() {
        let r = evaluateGreenDay(seed: [])
        XCTAssertEqual(r.rawTruth, .green)
        XCTAssertEqual(r.truth, .yellow, "no earlier record at all: first run keeps the hold")
        XCTAssertFalse(r.canPushKeyLift)
        let reason = DivergenceReason.make(result: r, manual: .default)
        XCTAssertEqual(reason?.text, "Confirming: first day of data")
        XCTAssertNotEqual(reason?.text, "Held from yesterday")

        let log = [record(daysAgo: 0, raw: .green, recovery: .green)]
        XCTAssertEqual(SelfReportReveal.truths(for: iso(daysAgo: 0), log: log)?.displayed, .yellow)
    }

    func testARealHoldStillReadsHeldFromYesterday() {
        let r = evaluateGreenDay(seed: [record(daysAgo: 1, raw: .yellow, recovery: .yellow)])
        XCTAssertEqual(r.truth, .yellow)
        XCTAssertEqual(DivergenceReason.make(result: r, manual: .default)?.text, "Held from yesterday")
    }
}
