import XCTest
@testable import HealthDashboard

final class SpO2Last28Tests: XCTestCase {

    private func pt(_ day: Int, _ spo2: Double?) -> DailyHealthPoint {
        DailyHealthPoint(dayISO: String(format: "2026-11-%02d", day), restingHR: nil, hrvMS: nil, sleepHours: nil,
                         sleepInBedHours: nil, respiratoryRate: nil, spo2Pct: spo2, wristTempDeltaC: nil, steps: nil,
                         activeEnergyKcal: nil, exerciseMinutes: nil, standHours: nil, workoutCount: nil,
                         workoutMinutes: nil, workoutEnergyKcal: nil, dailyTrimp: nil, bodyWeightLb: nil,
                         bodyFatPct: nil, leanMassLb: nil)
    }
    /// `n` prior days at 96.0, then today at `today`.
    private func series(prior n: Int = 10, today: Double?) -> [DailyHealthPoint] {
        (1...n).map { pt($0, 96.0) } + [pt(n + 1, today)]
    }
    private func last(_ pts: [DailyHealthPoint]) throws -> SpO2Last28.Row { try XCTUnwrap(SpO2Last28.rows(pts).last) }

    func testOnePointOneBelowBaselineScoresMinusOne() throws {
        let r = try last(series(today: 96.0 - 1.1))
        XCTAssertEqual(r.baseline ?? 0, 96.0, accuracy: 1e-9)
        XCTAssertEqual(r.delta ?? 0, -1.1, accuracy: 1e-9)
        XCTAssertEqual(r.score, -1)
    }

    func testTwoPointOneBelowScoresMinusTwo() throws { XCTAssertEqual(try last(series(today: 96.0 - 2.1)).score, -2) }

    func testPointNineBelowScoresZeroAndAboveBaselineScoresZero() throws {
        XCTAssertEqual(try last(series(today: 96.0 - 0.9)).score, 0)
        XCTAssertEqual(try last(series(today: 99.0)).score, 0)
    }

    func testNoPriorValueMeansNoBaselineAndScoreZero() throws {
        let first = try XCTUnwrap(SpO2Last28.rows([pt(1, 90.0)]).first)
        XCTAssertNil(first.baseline)
        XCTAssertEqual(first.score, 0)
        let allNilBefore = [pt(1, nil), pt(2, nil), pt(3, 90.0)]
        XCTAssertEqual(try last(allNilBefore).score, 0, "prior days exist but none has a value")
    }

    func testBaselineIsTheMedianOfPriorDaysExcludingTheDayItself() throws {
        // prior 96, 96, 90: median 96. Today 94.5 is 1.5 below -> -1. (A mean baseline of 94 would give 0.)
        let r = try last([pt(1, 96), pt(2, 96), pt(3, 90), pt(4, 94.5)])
        XCTAssertEqual(r.baseline ?? 0, 96, accuracy: 1e-9)
        XCTAssertEqual(r.score, -1)
    }

    func testBaselineWindowIsTheEnginesBaselineMaxDays() throws {
        // 30 prior days: the first two (80) fall outside the 28-day window, the rest are 96.
        let pts = [pt(1, 80), pt(2, 80)] + (3...30).map { pt($0, 96.0) } + [pt(31, 94.0)]
        let r = try last(pts)
        XCTAssertEqual(ReadinessTuning.baselineMaxDays, 28)
        XCTAssertEqual(r.baseline ?? 0, 96, accuracy: 1e-9)
        XCTAssertEqual(r.score, -1)
    }

    func testCountsAndLines() throws {
        let pts = series(prior: 10, today: 96.0 - 2.5) + [pt(12, 96.0 - 1.5)]
        let rows = SpO2Last28.rows(pts)
        XCTAssertEqual(SpO2Last28.daysBelowZero(rows).below, 2)
        XCTAssertEqual(SpO2Last28.daysBelowZero(rows).of, 12)
        let out = SpO2Last28.lines(rows)
        XCTAssertEqual(out.last, "  days below 0: 2 of 12")
        XCTAssertTrue(out.contains { $0.contains("2026-11-11") && $0.contains("93.5") && $0.contains("96.0") && $0.contains("-2.5") && $0.hasSuffix("score -2") })
    }

    func testOnlyTheLast28DaysAreListedButEarlierDaysFeedTheBaseline() {
        let pts = (1...40).map { pt($0, 96.0) }
        XCTAssertEqual(SpO2Last28.rows(pts).count, 28)
        XCTAssertEqual(SpO2Last28.rows(pts).first?.dayISO, "2026-11-13")
    }
}
