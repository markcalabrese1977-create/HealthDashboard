import XCTest
@testable import HealthDashboard

// The weekly card reads past days from the verdict log and today from the live result.
final class WeeklyFromLogTests: XCTestCase {

    private let wed = WeeklySummaryTests.wednesday          // Mon 2026-10-12 ... Sun 2026-10-18
    private func history() -> [DailyHealthPoint] { WeeklySummaryTests.fixture(endingOn: wed) }

    private func rec(_ iso: String, _ raw: ReadinessStatus, recovery: ReadinessStatus? = nil) -> DailyVerdictRecord {
        DailyVerdictRecord(dateISO: iso, rawTotal: 0, rawRecovery: 0, rawTruth: raw, rawRecoveryTruth: recovery ?? raw)
    }

    private let days = ["2026-10-12", "2026-10-13", "2026-10-14"]

    // MARK: scores

    func testPastDaysUseTheLoggedRawTruthGatedByThePreviousDayRecord() {
        // Sun 11 yellow (recovery) -> Mon 12 raw green is held to yellow; Tue 13 raw green after raw green.
        let input = WeeklyVerdictInput(
            records: [rec("2026-10-11", .yellow), rec("2026-10-12", .green), rec("2026-10-13", .green)],
            todayTruth: .green)
        let r = WeeklyVerdicts.scores(days: days, todayISO: "2026-10-14", input: input)
        XCTAssertEqual(r.scores, [1, 2, 2], "Mon held (1), Tue confirmed (2), today live green (2)")
        XCTAssertTrue(r.dropped.isEmpty)
    }

    func testDaysWithNoRecordAreDroppedAndTodayNeedsALiveTruth() {
        let input = WeeklyVerdictInput(records: [rec("2026-10-13", .red)], todayTruth: nil)
        let r = WeeklyVerdicts.scores(days: days, todayISO: "2026-10-14", input: input)
        XCTAssertEqual(r.scores, [0])
        XCTAssertEqual(r.dropped, ["2026-10-12", "2026-10-14"])
    }

    func testTodaysLogRecordIsIgnoredInFavorOfTheLiveResult() {
        let input = WeeklyVerdictInput(records: [rec("2026-10-14", .red)], todayTruth: .yellow)
        XCTAssertEqual(WeeklyVerdicts.scores(days: ["2026-10-14"], todayISO: "2026-10-14", input: input).scores, [1])
    }

    // MARK: build

    func testBuildTakesTheBadgeFromTheLogNotFromTheEngine() throws {
        // The fixture history is a good week (the engine-based build gives green). A log of red days
        // must win, which proves the engine is not what scores the days.
        let input = WeeklyVerdictInput(
            records: [rec("2026-10-12", .red), rec("2026-10-13", .red)], todayTruth: .red)
        let s = try XCTUnwrap(WeeklySummary.build(history: history(), verdicts: input, today: wed))
        XCTAssertEqual(try XCTUnwrap(s.avgReadinessScore), 0, accuracy: 1e-9)
        XCTAssertEqual(s.readinessColor, .red)
        XCTAssertEqual(s.scoredDays, 3)
    }

    func testBuildDoesNotTouchTheVerdictLog() throws {
        let suite = UserDefaults(suiteName: SharedStore.appGroupID)
        let before = suite?.data(forKey: SharedStore.verdictLogKey)
        _ = WeeklySummary.build(history: history(),
                                verdicts: WeeklyVerdictInput(records: [], todayTruth: .green), today: wed)
        XCTAssertEqual(suite?.data(forKey: SharedStore.verdictLogKey), before)
    }

    // MARK: today counts only on history that ends today

    private func live(_ truth: ReadinessStatus) -> ReadinessResult {
        var r = ReadinessResult.empty
        r.truth = truth
        r.rawTruth = truth
        r.flags = ["fixture"]   // a real evaluation, not the .empty placeholder
        return r
    }

    func testTodayCountsWhenTheLiveResultWasEvaluatedOnHistoryEndingToday() {
        XCTAssertEqual(WeeklyVerdictInput.todayTruth(live: live(.yellow), historyLastDayISO: "2026-10-14", todayISO: "2026-10-14"), .yellow)
    }

    // First open of a day: the live result comes from cached history that ends yesterday, so it is not
    // today's verdict. Today is not scored, whatever that result says.
    func testFirstOpenOfTheDayDoesNotCountACachedResultAsToday() throws {
        XCTAssertNil(WeeklyVerdictInput.todayTruth(live: live(.green), historyLastDayISO: "2026-10-13", todayISO: "2026-10-14"))
        XCTAssertNil(WeeklyVerdictInput.todayTruth(live: live(.green), historyLastDayISO: nil, todayISO: "2026-10-14"))
        XCTAssertNil(WeeklyVerdictInput.todayTruth(live: .empty, historyLastDayISO: "2026-10-14", todayISO: "2026-10-14"),
                     "the placeholder before the first evaluation is not a verdict")

        // End to end on Wednesday morning: history ends Tuesday, the cached result reads green, the log
        // has Monday and Tuesday. The card scores the two logged days and shows "2 of 3 days".
        let tuesday = WeeklySummaryTests.date(2026, 10, 13)
        let verdicts = WeeklyVerdictInput(
            records: [rec("2026-10-11", .green), rec("2026-10-12", .green), rec("2026-10-13", .green)],
            todayTruth: WeeklyVerdictInput.todayTruth(live: live(.green), historyLastDayISO: "2026-10-13", todayISO: "2026-10-14"))
        let s = try XCTUnwrap(WeeklySummary.build(
            history: WeeklySummaryTests.fixture(endingOn: tuesday), verdicts: verdicts, today: wed))
        XCTAssertEqual(s.thisWeek.map(\.dayISO), ["2026-10-12", "2026-10-13"])
        XCTAssertEqual(s.scoredDays, 2)
        XCTAssertEqual(s.elapsedDays, 3)
        XCTAssertEqual(s.scoredDaysNote, "2 of 3 days")
    }

    // MARK: "n of m days"

    func testDaysElapsedRunsMondayThroughToday() {
        let expected = [(12, 1), (13, 2), (14, 3), (15, 4), (16, 5), (17, 6), (18, 7)]
        for (day, n) in expected {
            XCTAssertEqual(WeeklySummary.daysElapsed(today: WeeklySummaryTests.date(2026, 10, day)), n, "Oct \(day)")
        }
        XCTAssertEqual(WeeklySummary.daysElapsed(today: WeeklySummaryTests.date(2026, 10, 11)), 7, "Sunday ends the previous week")
    }

    func testTheNoteShowsOnlyWhenSomeElapsedDayWasNotScored() throws {
        let tuesday = WeeklySummaryTests.date(2026, 10, 13)
        let all = try XCTUnwrap(WeeklySummary.build(
            history: WeeklySummaryTests.fixture(endingOn: tuesday),
            verdicts: WeeklySummaryTests.greenVerdicts(through: tuesday), today: tuesday))
        XCTAssertEqual(all.scoredDays, 2)
        XCTAssertNil(all.scoredDaysNote, "2 of 2: no note")

        let missingMonday = WeeklyVerdictInput(records: [], todayTruth: .green)
        let some = try XCTUnwrap(WeeklySummary.build(
            history: WeeklySummaryTests.fixture(endingOn: tuesday), verdicts: missingMonday, today: tuesday))
        XCTAssertEqual(some.scoredDaysNote, "1 of 2 days")
    }

    func testNoScoredDaysMeansNoAverageAndNoPill() throws {
        let s = try XCTUnwrap(WeeklySummary.build(
            history: history(), verdicts: WeeklyVerdictInput(records: [], todayTruth: nil), today: wed))
        XCTAssertNil(s.avgReadinessScore)
        XCTAssertEqual(s.scoredDays, 0)
        XCTAssertEqual(s.scoredDaysNote, "0 of 3 days")
    }

    // MARK: cache

    func testCacheKeyIsTheWeeksRecordsTodaysTruthAndTheWeekStart() {
        var cache = WeeklySummaryCache()
        let h = history()
        let base = [rec("2026-10-11", .green), rec("2026-10-12", .green), rec("2026-10-13", .green)]
        func get(_ records: [DailyVerdictRecord], _ truth: ReadinessStatus?, _ today: Date? = nil) {
            _ = cache.summary(history: h, verdicts: WeeklyVerdictInput(records: records, todayTruth: truth),
                              today: today ?? wed)
        }

        get(base, .green);                                XCTAssertEqual(cache.buildCount, 1)
        get(base, .green);                                XCTAssertEqual(cache.buildCount, 1, "same inputs")
        get(base + [rec("2026-09-20", .red)], .green);    XCTAssertEqual(cache.buildCount, 1, "a record older than the week is not in the key")
        get(base + [rec("2026-10-14", .red)], .green);    XCTAssertEqual(cache.buildCount, 2, "today's log record is part of the week's records")
        get(base, .yellow);                               XCTAssertEqual(cache.buildCount, 3, "today's live truth changed")
        get([rec("2026-10-11", .green), rec("2026-10-12", .red), rec("2026-10-13", .green)], .yellow)
        XCTAssertEqual(cache.buildCount, 4, "a record inside the week changed")
        get(base, .yellow, WeeklySummaryTests.date(2026, 10, 15))
        XCTAssertEqual(cache.buildCount, 5, "a new calendar day")
    }
}
