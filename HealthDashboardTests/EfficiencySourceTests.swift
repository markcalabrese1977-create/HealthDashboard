import XCTest
@testable import HealthDashboard

// Commit 3 of ui-consistency: every efficiency display uses ReadinessEngine.efficiency().
// Fixture: the Dec 5 device dump (asleep/in-bed hours).
@MainActor
final class EfficiencySourceTests: XCTestCase {

    private func night(_ day: String, _ asleep: Double, _ inBed: Double) -> DailyHealthPoint {
        var p = DailyHealthPoint(dayISO: day)
        p.sleepHours = asleep
        p.sleepInBedHours = inBed
        return p
    }

    private var dec5: [DailyHealthPoint] {
        [night("2026-11-29", 9.67, 9.90),
         night("2026-11-30", 7.40, 7.52),
         night("2026-12-01", 6.98, 7.19),
         night("2026-12-02", 7.66, 8.07),
         night("2026-12-03", 7.71, 7.78),   // gap 0.07 h: engine rejects
         night("2026-12-04", 8.24, 8.31),   // gap 0.07 h: engine rejects
         night("2026-12-05", 8.25, 9.49)]
    }

    func testPerNightIsNilWhereTheEngineRejects() {
        let eff = EfficiencySeries.perNight(dec5)
        XCTAssertNil(eff[4], "12-03")
        XCTAssertNil(eff[5], "12-04")
        XCTAssertEqual(eff[0] ?? -1, 9.67 / 9.90, accuracy: 1e-9)
        XCTAssertEqual(eff[6] ?? -1, 8.25 / 9.49, accuracy: 1e-9)
        // And it is exactly the engine function, point for point.
        for (p, e) in zip(dec5, eff) {
            XCTAssertEqual(e, ReadinessEngine.efficiency(asleep: p.sleepHours, inBed: p.sleepInBedHours))
        }
    }

    // Weekly "Sleep Eff": this week Mon 11-30 .. Sat 12-05, four accepted nights.
    // (7.40/7.52 + 6.98/7.19 + 7.66/8.07 + 8.25/9.49) / 4 = 94.33 %  (hand-checked)
    func testWeeklyAverageUsesAcceptedNightsOnly() throws {
        let week = Array(dec5.dropFirst())
        let avg = try XCTUnwrap(EfficiencySeries.averagePercent(week))
        XCTAssertEqual(avg, 94.33, accuracy: 0.01)
    }

    func testNoAcceptedNightIsNil() {
        XCTAssertNil(EfficiencySeries.averagePercent([night("d1", 7.71, 7.78), night("d2", 8.24, 8.31)]))
        XCTAssertNil(EfficiencySeries.averagePercent([]))
    }

    // The engine's other guards (not just the gap) now apply to the weekly number too.
    func testEngineLimitsApplyEverywhere() {
        XCTAssertNil(EfficiencySeries.perNight([night("short", 2.5, 3.0)])[0], "asleep < 3 h")
        XCTAssertNil(EfficiencySeries.perNight([night("wide", 6.0, 8.5)])[0], "in-bed gap > 2 h")
    }

    // Views must not re-derive asleep/in-bed themselves.
    func testViewsDoNotComputeEfficiencyThemselves() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for rel in ["HealthDashboard/ContentView.swift", "HealthDashboard/Health/WeeklySummaryView.swift"] {
            let text = try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
            XCTAssertFalse(text.contains("sleepInBedHours"), "\(rel) must use EfficiencySeries")
            XCTAssertFalse(text.contains("latestSleepEff"), "\(rel)")
        }
    }
}
