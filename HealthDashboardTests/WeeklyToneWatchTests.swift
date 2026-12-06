import XCTest
@testable import HealthDashboard

@MainActor
final class WeeklyToneWatchTests: XCTestCase {

    private func week(_ title: String, this: Double, prior: Double) -> WeeklySummary.MetricWeek {
        WeeklySummary.MetricWeek(title: title, thisWeekAvg: this, priorWeekAvg: prior, unit: "", higherIsBetter: true, formatDigits: 0)
    }

    func testRHRBand() {
        XCTAssertEqual(week("Resting HR", this: 62, prior: 60).tone, .neutral, "exactly 2 bpm is inside the band")
        XCTAssertEqual(week("Resting HR", this: 62.1, prior: 60).tone, .unfavorable)
        XCTAssertEqual(week("Resting HR", this: 57.9, prior: 60).tone, .favorable)
    }

    func testHRVBands() {
        XCTAssertEqual(week("HRV", this: 30.5, prior: 30).tone, .neutral)       // +1.7%
        XCTAssertEqual(week("HRV", this: 29, prior: 30).tone, .neutral)         // -3.3%
        XCTAssertEqual(week("HRV", this: 28, prior: 30).tone, .unfavorable)     // -6.7%
        XCTAssertEqual(week("HRV", this: 31.5, prior: 30).tone, .neutral)       // +5%: beyond neutral but the engine awards at +8%
        XCTAssertEqual(week("HRV", this: 33, prior: 30).tone, .favorable)       // +10%
    }

    func testSleepBand() {
        XCTAssertEqual(week("Sleep", this: 7.4, prior: 7.0).tone, .neutral)
        XCTAssertEqual(week("Sleep", this: 6.4, prior: 7.0).tone, .unfavorable)
        XCTAssertEqual(week("Sleep", this: 7.6, prior: 7.0).tone, .favorable)
    }

    func testUnscoredImprovementsStayGrey() {
        XCTAssertEqual(week("Resp Rate", this: 12.5, prior: 14).tone, .neutral, "a drop is never scored")
        XCTAssertEqual(week("Resp Rate", this: 15.5, prior: 14).tone, .unfavorable)
        XCTAssertEqual(week("Sleep Eff", this: 95, prior: 88).tone, .neutral, "an improvement is never scored")
        XCTAssertEqual(week("Sleep Eff", this: 84, prior: 90).tone, .unfavorable)
    }

    func testMoveBeyondNeutralDrivesArrow() {
        XCTAssertFalse(week("Resting HR", this: 61, prior: 60).movedBeyondNeutral)
        XCTAssertTrue(week("Resp Rate", this: 12.5, prior: 14).movedBeyondNeutral)
    }

    func testWatchUsesMetricPresentationNotItsOwnBands() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let s = try String(contentsOf: root.appendingPathComponent("HealthDashboardWatch/WatchRootView.swift"), encoding: .utf8)
        for banned in ["noiseThreshold", "favorability", "higherIsBetter"] {
            XCTAssertFalse(s.contains(banned), banned)
        }
        XCTAssertTrue(s.contains("MetricPresentation."))
    }
}
