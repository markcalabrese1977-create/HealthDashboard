import XCTest
@testable import HealthDashboard

// refresh-pipeline, commit B: the weekly summary is built once per change of its inputs.

final class WeeklySummaryCacheTests: XCTestCase {

    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedVerdict: Data?
    private var savedShadow: Data?

    override func setUp() {
        super.setUp()
        savedVerdict = suite?.data(forKey: SharedStore.verdictLogKey)
        savedShadow = suite?.data(forKey: SharedStore.shadowVerdictLogKey)
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        suite?.removeObject(forKey: SharedStore.shadowVerdictLogKey)
    }

    override func tearDown() {
        if let savedVerdict { suite?.set(savedVerdict, forKey: SharedStore.verdictLogKey) }
        else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        if let savedShadow { suite?.set(savedShadow, forKey: SharedStore.shadowVerdictLogKey) }
        else { suite?.removeObject(forKey: SharedStore.shadowVerdictLogKey) }
        super.tearDown()
    }

    /// 2026-05-01 ... 2026-05-28, today = Thursday 2026-05-28 at noon.
    private var history: [DailyHealthPoint] { (1...28).map { ReadinessParityTests.point(day: $0) } }
    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }
    private var today: Date { date(2026, 5, 28) }

    // Same output as a direct build, field by field.
    private func fingerprint(_ s: WeeklySummary?) -> String {
        guard let s else { return "nil" }
        let metrics = s.metrics.map { "\($0.title):\($0.thisWeekAvg.map { "\($0)" } ?? "-")/\($0.priorWeekAvg.map { "\($0)" } ?? "-")" }
        return [
            "this=" + s.thisWeek.map(\.dayISO).joined(separator: ","),
            "prior=" + s.priorWeek.map(\.dayISO).joined(separator: ","),
            "metrics=" + metrics.joined(separator: ";"),
            "narrative=" + s.narrative,
            "score=\(s.avgReadinessScore.map { "\($0)" } ?? "-")",
            "scored=\(s.scoredDays)/\(s.elapsedDays)",
            "color=\(s.readinessColor.rawValue)",
            "load=\(s.loadComparison == nil ? "nil" : "set")",
        ].joined(separator: "|")
    }

    private let green = WeeklyVerdictInput(
        records: (21...27).map { DailyVerdictRecord(dateISO: String(format: "2026-05-%02d", $0), rawTotal: 4, rawRecovery: 4,
                                                    rawTruth: .green, rawRecoveryTruth: .green) },
        todayTruth: .green)

    func testRepeatedReadsWithTheSameInputsBuildOnce() {
        var cache = WeeklySummaryCache()
        var builds = 0
        let build: WeeklySummaryCache.Build = { h, v, t in builds += 1; return WeeklySummary.build(history: h, verdicts: v, today: t) }

        for _ in 0..<10 { _ = cache.summary(history: history, verdicts: green, today: today, build: build) }

        XCTAssertEqual(builds, 1)
        XCTAssertEqual(cache.buildCount, 1)
    }

    func testRebuildsOnlyWhenHistoryTheWeeksVerdictsOrTheDayChange() {
        var cache = WeeklySummaryCache()
        var builds = 0
        let build: WeeklySummaryCache.Build = { h, v, t in builds += 1; return WeeklySummary.build(history: h, verdicts: v, today: t) }
        var h = history

        _ = cache.summary(history: h, verdicts: green, today: today, build: build)
        XCTAssertEqual(builds, 1)

        _ = cache.summary(history: h, verdicts: green, today: today.addingTimeInterval(3600), build: build)
        XCTAssertEqual(builds, 1, "later the same day: no rebuild")

        h[27] = ReadinessParityTests.point(day: 28, rhr: 70)
        _ = cache.summary(history: h, verdicts: green, today: today, build: build)
        XCTAssertEqual(builds, 2, "history changed")

        var yellowToday = green
        yellowToday.todayTruth = .yellow
        _ = cache.summary(history: h, verdicts: yellowToday, today: today, build: build)
        XCTAssertEqual(builds, 3, "today's live truth changed")

        _ = cache.summary(history: h, verdicts: yellowToday, today: date(2026, 5, 29), build: build)
        XCTAssertEqual(builds, 4, "a new calendar day changes the week window")

        _ = cache.summary(history: h, verdicts: yellowToday, today: date(2026, 5, 29), build: build)
        XCTAssertEqual(builds, 4)
    }

    func testCachedSummaryEqualsADirectBuild() {
        var cache = WeeklySummaryCache()
        let cached = cache.summary(history: history, verdicts: green, today: today)
        let direct = WeeklySummary.build(history: history, verdicts: green, today: today)
        XCTAssertNotNil(direct)
        XCTAssertEqual(fingerprint(cached), fingerprint(direct))

        var other = green
        other.todayTruth = .red
        XCTAssertEqual(fingerprint(cache.summary(history: history, verdicts: other, today: today)),
                       fingerprint(WeeklySummary.build(history: history, verdicts: other, today: today)))
    }

    func testAnEmptyResultIsCachedToo() {
        var cache = WeeklySummaryCache()
        var builds = 0
        let build: WeeklySummaryCache.Build = { h, v, t in builds += 1; return WeeklySummary.build(history: h, verdicts: v, today: t) }
        let short = Array(history.prefix(3))              // fewer than 7 days: build returns nil
        XCTAssertNil(cache.summary(history: short, verdicts: green, today: today, build: build))
        XCTAssertNil(cache.summary(history: short, verdicts: green, today: today, build: build))
        XCTAssertEqual(builds, 1)
    }

    // The build reads the log only through its input and never writes either log.
    func testBuildingWritesNeitherTheVerdictLogNorTheShadowLog() {
        var cache = WeeklySummaryCache()
        _ = cache.summary(history: history, verdicts: green, today: today)
        XCTAssertNil(suite?.data(forKey: SharedStore.verdictLogKey))
        XCTAssertNil(suite?.data(forKey: SharedStore.shadowVerdictLogKey))
    }
}
