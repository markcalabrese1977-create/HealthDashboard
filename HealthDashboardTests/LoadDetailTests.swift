import XCTest
@testable import HealthDashboard

/// Daily-event metrics (Strength Load, Training Load): a rest day is zero load, not missing data, so the
/// detail charts bars with empty rest-day slots, the hero never shows an undated prior-day value, and the
/// stat cells count sessions.
final class LoadDetailTests: XCTestCase {

    private func point(_ iso: String, strength: Double? = nil, trimp: Double? = nil) -> DailyHealthPoint {
        DailyHealthPoint(
            dayISO: iso, restingHR: 60, hrvMS: 30, sleepHours: 7.5, sleepInBedHours: 8, respiratoryRate: 15,
            spo2Pct: 97, wristTempDeltaC: 35, steps: 8000, activeEnergyKcal: 500, exerciseMinutes: 30,
            standHours: 10, workoutCount: strength == nil && trimp == nil ? 0 : 1, workoutMinutes: 0,
            workoutEnergyKcal: 0, dailyTrimp: trimp, mechanicalLoad: strength,
            bodyWeightLb: nil, bodyFatPct: nil, leanMassLb: nil)
    }

    /// 28 days ending 2026-12-06: sessions on Dec 5 (4200), Dec 3 (2500), Nov 30 (3100); every other day nil.
    private var history: [DailyHealthPoint] {
        (0..<28).map { i in
            let iso = DaySeries.dayISO(offset: i - 27, from: "2026-12-06")!
            switch iso {
            case "2026-12-05": return point(iso, strength: 4200, trimp: 80)
            case "2026-12-03": return point(iso, strength: 2500, trimp: 40)
            case "2026-11-30": return point(iso, strength: 3100)
            default: return point(iso)
            }
        }
    }

    private var noon: Date { // wall clock on 2026-12-06 (the running day), local time
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12))!
    }
    private var nextDay: Date { Calendar.current.date(byAdding: .day, value: 1, to: noon)! }

    // MARK: Bars

    func testRestDaysAreEmptySlotsAndSessionsAreBars() {
        let values = HealthMetric.strengthLoad.values(from: history)
        let slots = DaySeries.aligned(dayISOs: history.map(\.dayISO), values: values, days: 28)
        let heights = DayBarsLayout.heights(slots)
        XCTAssertEqual(heights.count, 28, "one slot per calendar day")
        XCTAssertEqual(heights.compactMap { $0 }.count, 3, "only the three session days draw")
        XCTAssertEqual(heights[26], 1.0, "Dec 5 is the tallest session")
        XCTAssertNil(heights[27], "Dec 6 (no session yet) is an empty slot")
        XCTAssertNil(heights[25], "Dec 4 (rest day) is an empty slot")
        XCTAssertNotNil(heights[24], "Dec 3")
        XCTAssertNotNil(heights[23 - 2], "Nov 30")
    }

    func testAZeroValueIsAlsoARestDayAndATinySessionStillShows() {
        let h = DayBarsLayout.heights([0, nil, 1, 1000])
        XCTAssertNil(h[0]); XCTAssertNil(h[1])
        XCTAssertEqual(h[2] ?? 0, DayBarsLayout.minimumFraction, accuracy: 1e-12)
        XCTAssertEqual(h[3], 1.0)
    }

    func testAnAllRestWindowDrawsNothing() {
        XCTAssertTrue(DayBarsLayout.heights([nil, nil, 0]).allSatisfy { $0 == nil })
    }

    func testOnlyTheTwoLoadMetricsAreDailyEvents() {
        XCTAssertEqual(HealthMetric.allCasesForTest.filter(\.isDailyEvent), [.trainingLoad, .strengthLoad])
    }

    // MARK: Hero

    private func hero(_ metric: HealthMetric, now: Date, drop: Int = 0) -> LoadHero {
        let h = Array(history.dropLast(drop))
        return LoadHero.make(dayISOs: h.map(\.dayISO), values: metric.values(from: h), now: now,
                             format: { metric.formatValue($0) })
    }

    func testHeroWhenTodayIsRunningAndHasNoLoadIsZeroTodaySoFar() {
        let h = hero(.strengthLoad, now: noon)       // last point is Dec 6 (nil), wall clock Dec 6
        XCTAssertEqual(h, LoadHero(value: "0", caption: "today so far"))
    }

    func testHeroWhenTheLastDayIsCompleteAndRestShowsTheLastSessionWithItsDate() {
        let h = hero(.strengthLoad, now: nextDay)    // Dec 6 is now a completed rest day
        XCTAssertEqual(h.value, "4.2K")
        XCTAssertEqual(h.caption, "last session Dec 5")
        XCTAssertNotNil(h.caption, "never an unlabelled prior-day value")
    }

    func testHeroWithALoadTodayIsLabelledTodaySoFar() {
        let h = hero(.trainingLoad, now: noon, drop: 1)   // history ends Dec 5 (80), clock still Dec 6
        XCTAssertEqual(h.value, "80")
        XCTAssertEqual(h.caption, "Dec 5", "a completed day's value carries its date")
        let today = [point("2026-12-06", trimp: 30)]
        let t = LoadHero.make(dayISOs: today.map(\.dayISO), values: today.map(\.dailyTrimp), now: noon, format: { "\(Int($0))" })
        XCTAssertEqual(t, LoadHero(value: "30", caption: "today so far"))
    }

    func testHeroWithNoSessionInTheWindowIsAnExplicitDash() {
        let none = (0..<28).map { point(DaySeries.dayISO(offset: $0 - 27, from: "2026-12-06")!) }
        let h = LoadHero.make(dayISOs: none.map(\.dayISO), values: none.map(\.mechanicalLoad), now: nextDay, format: { "\(Int($0))" })
        XCTAssertEqual(h.value, "—")
        XCTAssertNotNil(h.caption)
    }

    // MARK: Stat cells (sessions only)

    func testStatsCountSessionsNotDays() {
        let slotsValues = DayBarsLayout.sessions(HealthMetric.strengthLoad.values(from: history))
        let s = WindowedStats.make(dayISOs: history.map(\.dayISO), values: slotsValues)
        // Prior 7 days = Nov 29 ... Dec 5: sessions on Nov 30 (3100), Dec 3 (2500), Dec 5 (4200).
        XCTAssertEqual(s.sevenDayN, 3)
        XCTAssertEqual(s.sevenDayAvg ?? 0, (3100 + 2500 + 4200) / 3, accuracy: 1e-9)
        XCTAssertEqual(s.rangeN, 3)
        XCTAssertEqual(s.low, 2500)
        XCTAssertEqual(s.high, 4200)
        XCTAssertEqual(DayBarsText.sessionsNote(3), "n=3 sessions")
        XCTAssertEqual(DayBarsText.sessionsNote(1), "n=1 session")
    }

    func testTheCaptionStatesTheRestDayContract() {
        XCTAssertTrue(DayBarsText.caption(days: 28, endISO: "2026-12-06").hasSuffix("rest days empty"))
    }
}

private extension HealthMetric {
    static var allCasesForTest: [HealthMetric] {
        [.rhr, .hrv, .sleep, .wristTemp, .respRate, .sleepEff, .sleepEfficiency, .spo2, .trainingLoad, .strengthLoad]
    }
}
