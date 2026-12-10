import XCTest
@testable import HealthDashboard

// MetricPresentation derives baseline = cur - delta (the engine returns deltas, not baselines). This pins
// that identity against baselines computed independently here from the engine's rules. A future engine
// baseline change (window, filter, median rule) must fail this test.
@MainActor
final class BaselineIdentityTests: XCTestCase {

    private typealias F = PresentationFixtures

    private func median(_ xs: [Double]) -> Double? {
        let s = xs.sorted()
        guard !s.isEmpty else { return nil }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// 31 prior days (more than the 28-day cap) with outliers the engine filters out.
    private var fixture: [DailyHealthPoint] {
        F.history(priorDays: 31, prior: { i, p in
            p.restingHR = (i == 3) ? 20 : (i == 9) ? 130 : 58 + Double(i % 5)        // 20 and 130 filtered (35...110)
            p.hrvMS = (i == 4) ? 3 : (i == 11) ? 300 : 20 + Double(i % 7) * 1.5      // 3 and 300 filtered (5...250)
            p.sleepHours = 6.5 + Double(i % 4) * 0.5
            p.sleepInBedHours = 6.5 + Double(i % 4) * 0.5 + 0.2 + Double(i % 3) * 0.3
            p.wristTempDeltaC = 36.4 + Double(i % 3) * 0.1
            p.respiratoryRate = 14 + Double(i % 6) * 0.4
        }, today: { t in
            t.restingHR = 63
            t.hrvMS = 27.5
            t.sleepHours = 8.1
            t.sleepInBedHours = 8.6
            t.wristTempDeltaC = 36.7
            t.respiratoryRate = 15.4
        })
    }

    private var priorWindow: [DailyHealthPoint] {
        Array(fixture.dropLast().suffix(28))    // 28-day cap, last day excluded
    }

    func testCurMinusDeltaEqualsIndependentBaseline() throws {
        let hist = fixture
        let r = F.evaluate(hist)
        let today = try XCTUnwrap(hist.last)
        let w = priorWindow

        let rhrBase = try XCTUnwrap(median(w.compactMap { $0.restingHR }.filter { (35.0...110.0).contains($0) }))
        let hrvBase = try XCTUnwrap(median(w.compactMap { $0.hrvMS }.filter { (5.0...250.0).contains($0) }))
        let sleepTarget = ReadinessTuning.sleepNeedHours   // R3: fixed need, not a median
        let tempBase = try XCTUnwrap(median(w.compactMap { $0.wristTempDeltaC }))
        let rrBase = try XCTUnwrap(median(w.compactMap { $0.respiratoryRate }))

        XCTAssertEqual(today.restingHR! - r.rhrDelta!, rhrBase, accuracy: 1e-9)
        XCTAssertEqual(today.hrvMS! - r.hrvDelta!, hrvBase, accuracy: 1e-9)
        XCTAssertEqual(today.sleepHours! - r.sleepDelta!, sleepTarget, accuracy: 1e-9)
        XCTAssertEqual(today.wristTempDeltaC! - r.tempDelta!, tempBase, accuracy: 1e-9)
        XCTAssertEqual(today.respiratoryRate! - r.rrDelta!, rrBase, accuracy: 1e-9)

        // The presentation layer reports exactly those baselines.
        XCTAssertEqual(MetricPresentation.rhr(result: r, today: today).baselineValue ?? .nan, rhrBase, accuracy: 1e-9)
        XCTAssertEqual(MetricPresentation.hrv(result: r, today: today).baselineValue ?? .nan, hrvBase, accuracy: 1e-9)
        XCTAssertEqual(MetricPresentation.sleep(result: r, today: today).baselineValue ?? .nan, sleepTarget, accuracy: 1e-9)
        XCTAssertEqual(MetricPresentation.wristTemp(result: r, today: today).baselineValue ?? .nan, tempBase, accuracy: 1e-9)
        XCTAssertEqual(MetricPresentation.respRate(result: r, today: today).baselineValue ?? .nan, rrBase, accuracy: 1e-9)
    }

    /// Efficiency is read from result.effBase, not derived.
    func testEfficiencyBaselineIsTheEnginesOwn() throws {
        let hist = fixture
        let r = F.evaluate(hist)
        let effs = priorWindow.compactMap { ReadinessEngine.efficiency(asleep: $0.sleepHours, inBed: $0.sleepInBedHours) }
        let base = try XCTUnwrap(median(effs))
        XCTAssertEqual(r.effBase ?? .nan, base, accuracy: 1e-9)
        XCTAssertEqual(MetricPresentation.sleepEfficiency(result: r).baselineValue ?? .nan, base, accuracy: 1e-9)
    }

    /// `cur` must be the history.last point the engine evaluated. Any other point (yesterday, or a stale
    /// snapshot value) breaks the identity, so callers cannot pass one by accident unnoticed.
    func testWrongCurrentValueBreaksTheIdentity() throws {
        let hist = fixture
        let r = F.evaluate(hist)
        let yesterday = hist[hist.count - 2]
        let right = MetricPresentation.rhr(result: r, today: hist.last).baselineValue
        let wrong = MetricPresentation.rhr(result: r, today: yesterday).baselineValue
        XCTAssertNotEqual(right ?? .nan, wrong ?? .nan, accuracy: 0.01)
    }

    func testNilDeltaMeansNilBaselineAndDash() {
        var r = ReadinessResult.empty
        r.rhrDelta = nil
        var today = DailyHealthPoint(dayISO: "2026-12-05")
        today.restingHR = 64
        let d = MetricPresentation.rhr(result: r, today: today)
        XCTAssertNil(d.baselineValue)
        XCTAssertNil(d.baselineText)
        XCTAssertNil(d.deltaText)
        XCTAssertEqual(d.tone, .neutral)
        // No current value: also nothing derived, even with a delta present.
        r.rhrDelta = 1.9
        let none = MetricPresentation.rhr(result: r, today: DailyHealthPoint(dayISO: "2026-12-05"))
        XCTAssertNil(none.baselineValue)
        XCTAssertEqual(none.valueText, "—")
    }
}
