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

// Written after the implementation (the API they call did not exist before it), so not red first.
final class F62F18HelperTests: XCTestCase {
    func testPointDotsOnlyWhenRequestedAndANightIsMissing() {
        XCTAssertTrue(Sparkline.drawsPointDots(true, values: [90, nil, 88]))
        XCTAssertFalse(Sparkline.drawsPointDots(true, values: [90, 89, 88]), "no missing night: plain line")
        XCTAssertFalse(Sparkline.drawsPointDots(false, values: [90, nil, 88]), "not requested")
    }

    func testResolveHoldsOnlyOnAFirstRun() {
        XCTAssertEqual(DisplayedTruth.resolve(raw: .green, previous: nil), .yellow, "default: first run")
        XCTAssertEqual(DisplayedTruth.resolve(raw: .green, previous: nil, hasEarlierRecord: true), .green)
        XCTAssertEqual(DisplayedTruth.resolve(raw: .yellow, previous: nil, hasEarlierRecord: true), .yellow)
    }

    func testEfficiencyDirectCall() {
        XCTAssertNotNil(ReadinessEngine.efficiency(asleep: 6.4, inBed: 8.41, awakeMinutes: 120.7))
        XCTAssertNil(ReadinessEngine.efficiency(asleep: 6.4, inBed: 8.41))
        XCTAssertNil(ReadinessEngine.efficiency(asleep: 6.4, inBed: 8.41, awakeMinutes: nil))
    }

    /// Week of Mon 12/14: the day before (12/13) has no record, so whether 12/14 is held depends on a record
    /// older than the filtered window; that travels as a Bool, not as a record in the cache key.
    func testWeeklyWindowCarriesWhetherAnOlderRecordExists() {
        func rec(_ d: String) -> DailyVerdictRecord {
            DailyVerdictRecord(dateISO: d, rawTotal: 0, rawRecovery: 0, rawTruth: .green, rawRecoveryTruth: .green)
        }
        let all = [rec("2026-12-10"), rec("2026-12-14")]
        XCTAssertTrue(WeeklyVerdicts.hasRecordBeforeWindow(records: all, weekStartISO: "2026-12-14"))
        XCTAssertFalse(WeeklyVerdicts.hasRecordBeforeWindow(records: [rec("2026-12-14")], weekStartISO: "2026-12-14"))
        XCTAssertFalse(WeeklyVerdicts.hasRecordBeforeWindow(records: all + [rec("2026-12-13")], weekStartISO: "2026-12-14"),
                       "the day before the week has a record: older ones cannot matter")
        let window = WeeklyVerdicts.relevant(records: all, weekStartISO: "2026-12-14")
        XCTAssertEqual(window.map(\.dateISO), ["2026-12-14"])
        func score(_ before: Bool) -> [Int] {
            WeeklyVerdicts.scores(days: ["2026-12-14"], todayISO: "2026-12-20",
                                  input: WeeklyVerdictInput(records: window, todayTruth: nil, hasRecordBeforeWindow: before)).scores
        }
        XCTAssertEqual(score(true), [WeeklyVerdicts.score(.green)], "gap: no hold")
        XCTAssertEqual(score(false), [WeeklyVerdicts.score(.yellow)], "first run: held")
    }
}

// Added after the mutation table showed survivors at ReadinessEngine.swift:148, :232, :412 and
// WeeklySummaryCache.swift:39. Not red first (the code was already in place); aim shown by re-running those.
final class F62F18SurvivorTests: XCTestCase {

    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedLog: Data?
    override func setUp() { super.setUp(); savedLog = suite?.data(forKey: SharedStore.verdictLogKey); suite?.removeObject(forKey: SharedStore.verdictLogKey) }
    override func tearDown() {
        if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) } else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        super.tearDown()
    }

    private func awakeNight(day: Int, asleep: Double, inBed: Double, awake: Double) -> DailyHealthPoint {
        var p = ReadinessParityTests.point(day: day, sleep: asleep, inBed: inBed)
        p.sleepAwakeMinutes = awake
        return p
    }

    /// Baseline nights whose 2.5 h gap is mostly awake time now count toward the 28-day norm.
    func testAwakeExplainedNightsEnterTheBaseline() throws {
        let history = (1...27).map { awakeNight(day: $0, asleep: 6.0, inBed: 8.5, awake: 60) }
            + [ReadinessParityTests.point(day: 28)]
        let r = ReadinessEngine.evaluate(history: history, manual: .default)
        XCTAssertEqual(try XCTUnwrap(r.effBase), 6.0 / 8.5, accuracy: 1e-9)
    }

    /// The 12/23 shape against a normal baseline: efficiency is measured, so the raw flag and the old-rule
    /// score are logged as on any low-efficiency night.
    func testThe1223ShapeLogsTheRawFlagAndTheOldRuleScore() throws {
        let history = (1...27).map { ReadinessParityTests.point(day: $0) }
            + [awakeNight(day: 28, asleep: 6.4, inBed: 8.41, awake: 120.7)]
        _ = ReadinessEngine.evaluate(history: history, manual: .default)
        let rec = try XCTUnwrap(SharedStore.loadVerdictLog().first { $0.dateISO == LiveEvaluationPolicy.todayISO(now: Date()) })
        XCTAssertTrue(rec.sleepEffLow)
        XCTAssertEqual(rec.signalScores?.sleepEff, -1)
    }

    /// The cache computes the older-record flag from the full log it is given.
    func testWeeklyCachePassesTheOlderRecordFlag() {
        func rec(_ d: String) -> DailyVerdictRecord {
            DailyVerdictRecord(dateISO: d, rawTotal: 0, rawRecovery: 0, rawTruth: .green, rawRecoveryTruth: .green)
        }
        var cache = WeeklySummaryCache()
        var seen: WeeklyVerdictInput?
        _ = cache.summary(history: [], verdicts: WeeklyVerdictInput(records: [rec("2026-12-10"), rec("2026-12-14")], todayTruth: nil),
                          today: WeeklySummaryTests.date(2026, 12, 16), build: { _, v, _ in seen = v; return nil })
        XCTAssertEqual(seen?.hasRecordBeforeWindow, true)
        XCTAssertEqual(seen?.records.map(\.dateISO), ["2026-12-14"])
    }
}
