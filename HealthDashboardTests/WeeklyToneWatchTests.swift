import XCTest
@testable import HealthDashboard

@MainActor
final class WeeklyToneWatchTests: XCTestCase {

    private func week(_ title: String, this: Double, prior: Double) -> WeeklySummary.MetricWeek {
        WeeklySummary.MetricWeek(title: title, thisWeekAvg: this, priorWeekAvg: prior, unit: "", higherIsBetter: true, formatDigits: 0)
    }

    func testEfficiencyDeltaIsPercentagePointsButTheValueStaysPercent() {
        let eff = WeeklySummary.MetricWeek(title: "Sleep Eff", thisWeekAvg: 94, priorWeekAvg: 91, unit: "%", higherIsBetter: true, formatDigits: 0)
        XCTAssertEqual(eff.deltaUnit, "pp")
        XCTAssertEqual(eff.unit, "%", "the weekly value is still a percentage")
        let hrv = WeeklySummary.MetricWeek(title: "HRV", thisWeekAvg: 30, priorWeekAvg: 29, unit: "ms", higherIsBetter: true, formatDigits: 0)
        XCTAssertEqual(hrv.deltaUnit, "ms")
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

@MainActor
final class WeeklyNarrativeToneTests: XCTestCase {
    private func w(_ t: String, _ a: Double, _ b: Double) -> WeeklySummary.MetricWeek {
        WeeklySummary.MetricWeek(title: t, thisWeekAvg: a, priorWeekAvg: b, unit: "", higherIsBetter: true, formatDigits: 0)
    }

    func testDirectionIsTheEngineTone() {
        XCTAssertEqual(w("Resting HR", 61.5, 60).direction, .neutral, "inside +/-2 bpm: no 'elevated'")
        XCTAssertEqual(w("Resting HR", 63, 60).direction, .down)
        XCTAssertEqual(w("Resting HR", 57, 60).direction, .up)
        XCTAssertEqual(w("HRV", 33, 30).direction, .up)
        XCTAssertEqual(w("HRV", 28, 30).direction, .down)
        XCTAssertEqual(w("Resp Rate", 12, 14).direction, .neutral, "a drop is not scored")
        XCTAssertEqual(w("Resp Rate", 15.5, 14).direction, .down)
    }

    func testArrowAndNarrativeCannotDisagree() {
        for m in [w("Resting HR", 63, 60), w("HRV", 33, 30), w("Sleep", 6.4, 7.0), w("Resp Rate", 12, 14), w("HRV", 30.5, 30)] {
            switch m.tone {
            case .favorable:   XCTAssertEqual(m.direction, .up)
            case .unfavorable: XCTAssertEqual(m.direction, .down)
            case .neutral:     XCTAssertEqual(m.direction, .neutral)
            }
        }
    }
}
