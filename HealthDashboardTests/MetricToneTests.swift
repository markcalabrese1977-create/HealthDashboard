import XCTest
@testable import HealthDashboard

// Tone must equal the sign of the engine's own score, driven through the real evaluate() at every band
// boundary (margins either side: the engine compares unrounded values).
@MainActor
final class MetricToneTests: XCTestCase {

    private typealias F = PresentationFixtures

    private func expectedTone(_ sign: Int) -> MetricTone {
        sign < 0 ? .unfavorable : (sign > 0 ? .favorable : .neutral)
    }

    private func check(_ label: String, _ history: [DailyHealthPoint], driver: String,
                       tone: (ReadinessResult, DailyHealthPoint?) -> MetricTone,
                       expect: MetricTone, file: StaticString = #filePath, line: UInt = #line) {
        let r = F.evaluate(history)
        let sign = F.engineSign(r, driver: driver)
        XCTAssertEqual(expectedTone(sign), expect, "\(label): engine score sign disagrees with the expectation", file: file, line: line)
        XCTAssertEqual(tone(r, history.last), expect, "\(label): presentation tone", file: file, line: line)
    }

    // MARK: RHR (±2 bpm)
    func testRHR() {
        func h(_ today: Double) -> [DailyHealthPoint] {
            F.history(prior: { _, p in p.restingHR = 60 }, today: { $0.restingHR = today })
        }
        let t: (ReadinessResult, DailyHealthPoint?) -> MetricTone = { MetricPresentation.rhr(result: $0, today: $1).tone }
        check("+2.0", h(62.0), driver: "RHR", tone: t, expect: .neutral)
        check("+2.1", h(62.1), driver: "RHR", tone: t, expect: .unfavorable)
        check("-2.0", h(58.0), driver: "RHR", tone: t, expect: .neutral)
        check("-2.1", h(57.9), driver: "RHR", tone: t, expect: .favorable)
    }

    // MARK: HRV (-5% / +8% / +20% of baseline)
    func testHRVBands() {
        func h(_ f: Double) -> [DailyHealthPoint] {
            F.history(prior: { _, p in p.hrvMS = 25 }, today: { $0.hrvMS = 25 * (1 + f) })
        }
        let t: (ReadinessResult, DailyHealthPoint?) -> MetricTone = { MetricPresentation.hrv(result: $0, today: $1).tone }
        check("-4.9%", h(-0.049), driver: "HRV", tone: t, expect: .neutral)
        check("-5.1%", h(-0.051), driver: "HRV", tone: t, expect: .unfavorable)
        check("-35%", h(-0.35), driver: "HRV", tone: t, expect: .unfavorable)
        check("+7.9%", h(0.079), driver: "HRV", tone: t, expect: .neutral)
        check("+8.1%", h(0.081), driver: "HRV", tone: t, expect: .favorable)
        check("+19.9%", h(0.199), driver: "HRV", tone: t, expect: .favorable)
        check("+20.1%", h(0.201), driver: "HRV", tone: t, expect: .favorable)
    }

    func testHRVPercentIsDeltaOverBaseline() {
        let hist = F.history(prior: { _, p in p.hrvMS = 25 }, today: { $0.hrvMS = 28.5 })
        let d = MetricPresentation.hrv(result: F.evaluate(hist), today: hist.last)
        XCTAssertEqual(d.percentText, "+14%")
        XCTAssertEqual(d.baselineValue ?? 0, 25, accuracy: 1e-9)
    }

    // MARK: Sleep (short > 0.5 h vs the fixed 7.5 h need; no +1 above need, S3)
    func testSleepBandsAgainstFixedNeed() {
        func h(_ today: Double) -> [DailyHealthPoint] {
            F.history(prior: { _, p in p.sleepHours = 8.0 }, today: { $0.sleepHours = today })
        }
        let t: (ReadinessResult, DailyHealthPoint?) -> MetricTone = { MetricPresentation.sleep(result: $0, today: $1).tone }
        check("-0.5", h(7.0), driver: "Sleep", tone: t, expect: .neutral)
        check("-0.6", h(6.9), driver: "Sleep", tone: t, expect: .unfavorable)
        check("+1.0", h(8.5), driver: "Sleep", tone: t, expect: .neutral)
        check("+1.1", h(8.6), driver: "Sleep", tone: t, expect: .neutral)   // S3: no promotion, long sleep is neutral
    }

    func testSleepBandConstantsMatchEngineTuning() {
        XCTAssertEqual(MetricBands.sleepShortHours, ReadinessTuning.sleepNoPenaltyMaxShortHours)
    }

    /// R3 closed the old divergence: with a 6.5 h median the engine no longer awards +1 below need.
    /// 7.1 h is 0.4 h short of the fixed 7.5 h need: score 0 and tone neutral, whatever the median.
    func testSleepNoDivergenceWithLowMedian() {
        let hist = F.history(prior: { _, p in p.sleepHours = 6.5 }, today: { $0.sleepHours = 7.1 })
        let r = F.evaluate(hist)
        XCTAssertEqual(F.engineSign(r, driver: "Sleep"), 0, "engine scores 0 (0.4 h short of 7.5)")
        XCTAssertEqual(MetricPresentation.sleep(result: r, today: hist.last).tone, .neutral)
    }

    // MARK: Wrist temp (only a rise > +0.2 °C scores)
    func testWristTemp() {
        // R1: temp scores only when corroborated. `corroborated` adds RHR +3.1 (rhrUp3) on today.
        func h(_ today: Double, corroborated: Bool = true) -> [DailyHealthPoint] {
            F.history(prior: { _, p in p.wristTempDeltaC = 36.6; p.restingHR = 60 },
                      today: { $0.wristTempDeltaC = today; $0.restingHR = corroborated ? 63.1 : 60 })
        }
        let t: (ReadinessResult, DailyHealthPoint?) -> MetricTone = { MetricPresentation.wristTemp(result: $0, today: $1).tone }
        check("+0.19", h(36.79), driver: "Wrist Temp", tone: t, expect: .neutral)
        check("+0.21", h(36.81), driver: "Wrist Temp", tone: t, expect: .unfavorable)
        check("-0.32", h(36.28), driver: "Wrist Temp", tone: t, expect: .neutral)
        // Uncorroborated: the engine scores 0, so the tile is neutral at any size (R1).
        check("+0.21 uncorroborated", h(36.81, corroborated: false), driver: "Wrist Temp", tone: t, expect: .neutral)
        check("+0.5 uncorroborated", h(37.1, corroborated: false), driver: "Wrist Temp", tone: t, expect: .neutral)
        check("+1.07 uncorroborated", h(37.67, corroborated: false), driver: "Wrist Temp", tone: t, expect: .neutral)
        // R1 (memory): a -0.5 °C drop scores 0 — no flag, no driver — and is neutral on screen.
        let low = F.history(prior: { _, p in p.wristTempDeltaC = 36.6 }, today: { $0.wristTempDeltaC = 36.1 })
        let r = F.evaluate(low)
        XCTAssertTrue(r.drivers.allSatisfy { $0.label != "Wrist Temp" })
        XCTAssertFalse(r.flags.contains("Wrist Temp ↑"))
        XCTAssertEqual(MetricPresentation.wristTemp(result: r, today: low.last).tone, .neutral)
    }

    // MARK: Respiratory rate (only a rise >= +1 br/min scores)
    func testRespRate() {
        func h(_ today: Double) -> [DailyHealthPoint] {
            F.history(prior: { _, p in p.respiratoryRate = 15 }, today: { $0.respiratoryRate = today })
        }
        let t: (ReadinessResult, DailyHealthPoint?) -> MetricTone = { MetricPresentation.respRate(result: $0, today: $1).tone }
        check("+0.9", h(15.9), driver: "Respiratory Rate", tone: t, expect: .neutral)
        check("+1.0", h(16.0), driver: "Respiratory Rate", tone: t, expect: .unfavorable)
        check("-1.5", h(13.5), driver: "Respiratory Rate", tone: t, expect: .neutral)
        check("-1.03 (Dec 5)", h(13.97), driver: "Respiratory Rate", tone: t, expect: .neutral)
    }

    // MARK: Efficiency (S3: the score is retired; the tile measures and is always neutral)
    func testEfficiency() {
        func h(inBed: Double) -> [DailyHealthPoint] {
            F.history(prior: { _, p in p.sleepHours = 7.0; p.sleepInBedHours = 7.5 },
                      today: { $0.sleepHours = 7.0; $0.sleepInBedHours = inBed })
        }
        let t: (ReadinessResult, DailyHealthPoint?) -> MetricTone = { r, _ in MetricPresentation.sleepEfficiency(result: r).tone }
        check("-0.034", h(inBed: 7.78), driver: "Sleep Efficiency", tone: t, expect: .neutral)
        check("-0.058", h(inBed: 8.0), driver: "Sleep Efficiency", tone: t, expect: .neutral)   // S3: was .unfavorable
        check("+0.039", h(inBed: 7.2), driver: "Sleep Efficiency", tone: t, expect: .neutral)
    }

    // MARK: Plausibility (engine does not score implausible readings)
    func testImplausibleReadingsAreNeutral() {
        let hist = F.history(prior: { _, p in p.restingHR = 60 }, today: { $0.restingHR = 120 })
        let r = F.evaluate(hist)
        XCTAssertEqual(F.engineSign(r, driver: "RHR"), 0)
        XCTAssertEqual(MetricPresentation.rhr(result: r, today: hist.last).tone, .neutral)
    }
}
