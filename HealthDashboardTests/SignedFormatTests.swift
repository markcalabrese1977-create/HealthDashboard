import XCTest
@testable import HealthDashboard

// Commit 1 of ui-consistency: signed deltas never lose their sign, and the wrist-temp detail hero
// shows the engine deviation, not the absolute reading.
@MainActor
final class SignedFormatTests: XCTestCase {

    private let m = SignedFormat.minus

    func testNumberSignsAndZero() {
        XCTAssertEqual(SignedFormat.number(1.94, decimals: 1), "+1.9")
        XCTAssertEqual(SignedFormat.number(-0.32, decimals: 1), "\(m)0.3")
        XCTAssertEqual(SignedFormat.number(-0.04, decimals: 1), "0.0", "rounds to zero: no sign, no −0.0")
        XCTAssertEqual(SignedFormat.number(0.04, decimals: 1), "0.0")
        XCTAssertEqual(SignedFormat.number(-0.4, decimals: 0), "0", "-0.4 pp must not print -0")
        XCTAssertEqual(SignedFormat.number(-12, decimals: 0), "\(m)12")
    }

    func testDurationRoundsMinutesWithCarry() {
        XCTAssertEqual(SignedFormat.duration(8.25), "8h 15m")
        XCTAssertEqual(SignedFormat.duration(7.9999), "8h 0m", "carry, never 7h 60m")
        XCTAssertEqual(SignedFormat.durationDelta(0.06), "+0h 4m")
        XCTAssertEqual(SignedFormat.durationDelta(-0.5), "\(m)0h 30m")
        XCTAssertEqual(SignedFormat.durationDelta(-1.25), "\(m)1h 15m")
        XCTAssertEqual(SignedFormat.durationDelta(0.001), "0h 0m")
    }

    // The three branches that used abs(d) after a sign that was "" for negatives.
    func testNegativeDeltasKeepTheirMinusInDetail() {
        XCTAssertEqual(MetricDetailText.deltaLine(metric: .sleep, delta: -0.5), "\(m)0h 30m vs baseline")
        XCTAssertEqual(MetricDetailText.deltaLine(metric: .trainingLoad, delta: -22.4), "\(m)22 pts vs baseline")
        XCTAssertEqual(MetricDetailText.deltaLine(metric: .strengthLoad, delta: -2500), "\(m)2.5K vs baseline")
    }

    func testPositiveAndDefaultDeltas() {
        XCTAssertEqual(MetricDetailText.deltaLine(metric: .sleep, delta: 0.5), "+0h 30m vs baseline")
        XCTAssertEqual(MetricDetailText.deltaLine(metric: .trainingLoad, delta: 22.4), "+22 pts vs baseline")
        XCTAssertEqual(MetricDetailText.deltaLine(metric: .strengthLoad, delta: 2500), "+2.5K vs baseline")
        XCTAssertEqual(MetricDetailText.deltaLine(metric: .rhr, delta: 1.88), "+1.9 bpm vs baseline")
        XCTAssertEqual(MetricDetailText.deltaLine(metric: .sleepEfficiency, delta: -0.094), "\(m)9 pp vs norm")
    }

    func testEfficiencyHeroLineNeverPrintsNegativeZero() {
        XCTAssertEqual(MetricDetailText.efficiencyDeltaLine(delta: -0.004, base: 0.93), "0 pp vs 93% norm")
        XCTAssertEqual(MetricDetailText.efficiencyDeltaLine(delta: -0.05, base: 0.93), "\(m)5 pp vs 93% norm")
    }

    // 12-05 device log: Temp=36.28, TempBase=36.60 -> engine tempDelta -0.32.
    func testWristTempHeroIsTheDeviationNotTheAbsoluteReading() throws {
        let hero = try XCTUnwrap(MetricDetailText.wristTempHero(tempDelta: -0.32, current: 36.28))
        XCTAssertEqual(hero.headline, "\(m)0.3 °C")
        XCTAssertEqual(hero.subline, "36.28 °C vs 36.60 °C baseline")
        XCTAssertFalse(hero.headline.hasPrefix("+36"))
    }

    func testWristTempHeroUnavailableWithoutBothInputs() {
        XCTAssertNil(MetricDetailText.wristTempHero(tempDelta: nil, current: 36.28))
        XCTAssertNil(MetricDetailText.wristTempHero(tempDelta: -0.3, current: nil))
    }

    func testAbsoluteTempAndSleepValuesFormatUnsigned() {
        XCTAssertEqual(HealthMetric.wristTemp.formatValue(36.28), "36.28 °C")
        XCTAssertEqual(HealthMetric.sleep.formatValue(8.25), "8h 15m")
    }
}
