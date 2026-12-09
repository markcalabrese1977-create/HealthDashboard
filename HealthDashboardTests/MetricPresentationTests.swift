import XCTest
@testable import HealthDashboard

// Golden values from the Dec 5 device dump, plus rounding honesty and chart-span derivation.
@MainActor
final class MetricPresentationTests: XCTestCase {

    private var dec5Result: ReadinessResult {
        var r = ReadinessResult.empty
        r.rhrDelta = 1.88
        r.hrvDelta = 3.26          // ms: 26.78 - 23.52
        r.sleepDelta = 0.06
        r.tempDelta = -0.32
        r.rrDelta = -1.03
        r.effCur = 0.87
        r.effBase = 0.96
        r.effDelta = -0.09
        return r
    }

    private var dec5Today: DailyHealthPoint {
        var p = DailyHealthPoint(dayISO: "2026-12-05")
        p.restingHR = 64.00
        p.hrvMS = 26.78
        p.sleepHours = 8.25
        p.wristTempDeltaC = 36.28
        p.respiratoryRate = 18.27
        return p
    }

    private let m = SignedFormat.minus

    func testRHR() {
        let d = MetricPresentation.rhr(result: dec5Result, today: dec5Today)
        XCTAssertEqual(d.valueText, "64")
        XCTAssertEqual(d.deltaText, "+1.9")
        XCTAssertEqual(d.deltaLine, "+1.9 bpm vs 28d median")
        XCTAssertEqual(d.baselineValue ?? 0, 62.12, accuracy: 1e-9)
        XCTAssertEqual(d.baselineText, "62.1 bpm")
        XCTAssertEqual(d.tone, .neutral, "1.88 <= 2: the engine scores 0")
    }

    func testHRV() {
        let d = MetricPresentation.hrv(result: dec5Result, today: dec5Today)
        XCTAssertEqual(d.valueText, "27")
        XCTAssertEqual(d.deltaText, "+3")
        XCTAssertEqual(d.percentText, "+14%")
        XCTAssertEqual(d.baselineValue ?? 0, 23.52, accuracy: 1e-9)
        XCTAssertEqual(d.tone, .favorable, "+13.9% > +8%: the engine awards +1")
    }

    func testSleep() {
        let d = MetricPresentation.sleep(result: dec5Result, today: dec5Today)
        XCTAssertEqual(d.valueText, "8h 15m")
        XCTAssertEqual(d.deltaLine, "+0.1 h vs target")
        XCTAssertEqual(d.baselineName?.label, "Sleep target")
        XCTAssertEqual(d.baselineValue ?? 0, 8.19, accuracy: 1e-9)
        XCTAssertEqual(d.baselineText, "8h 11m")
        XCTAssertEqual(d.tone, .neutral)
    }

    func testWristTempAndRespRate() {
        let t = MetricPresentation.wristTemp(result: dec5Result, today: dec5Today)
        XCTAssertEqual(t.valueText, "36.28")
        XCTAssertEqual(t.deltaText, "\(m)0.3")
        XCTAssertEqual(t.baselineText, "36.60 °C")
        XCTAssertEqual(t.tone, .neutral, "below baseline is never scored")
        let r = MetricPresentation.respRate(result: dec5Result, today: dec5Today)
        XCTAssertEqual(r.valueText, "18.3")
        XCTAssertEqual(r.deltaText, "\(m)1.0")
        XCTAssertEqual(r.tone, .neutral, "below baseline is never scored")
    }

    func testEfficiency() {
        let d = MetricPresentation.sleepEfficiency(result: dec5Result)
        XCTAssertEqual(d.valueText, "87%")
        XCTAssertEqual(d.deltaLine, "\(m)9 pp vs 28d norm")
        XCTAssertEqual(d.baselineText, "96%")
        XCTAssertEqual(d.tone, .neutral, "S3: the efficiency score is retired, so the tile never judges (was .unfavorable at -9 pp)")
        let none = MetricPresentation.sleepEfficiency(result: ReadinessResult.empty)
        XCTAssertEqual(none.valueText, "—")
        XCTAssertNil(none.deltaText)
        XCTAssertNil(none.baselineName)
    }

    func testLoadsAreUnscoredAndNeutral() {
        var p = DailyHealthPoint(dayISO: "2026-12-05")
        p.dailyTrimp = 86
        let t = MetricPresentation.trainingLoad(today: p)
        XCTAssertEqual(t.valueText, "86")
        XCTAssertNil(t.deltaText)
        XCTAssertEqual(t.tone, .neutral)
        XCTAssertEqual(t.unavailableNote, "not scored")
        XCTAssertEqual(MetricPresentation.strengthLoad(today: nil).valueText, "—")
    }

    // Display rounding is honest: |displayed - true| <= half a display step, for every signal,
    // and tone is taken from the TRUE value, never from the rounded text.
    func testRoundingIsHonestAcrossASweep() {
        var d = -6.0
        while d <= 6.0 {
            var r = ReadinessResult.empty
            r.rhrDelta = d; r.hrvDelta = d; r.sleepDelta = d / 3; r.tempDelta = d / 5; r.rrDelta = d / 2
            r.effCur = 0.9; r.effBase = 0.9 - d / 100; r.effDelta = d / 100
            var p = DailyHealthPoint(dayISO: "2026-12-05")
            p.restingHR = 64; p.hrvMS = 30; p.sleepHours = 8; p.wristTempDeltaC = 36.5; p.respiratoryRate = 16
            let all = [MetricPresentation.rhr(result: r, today: p),
                       MetricPresentation.hrv(result: r, today: p),
                       MetricPresentation.sleep(result: r, today: p),
                       MetricPresentation.wristTemp(result: r, today: p),
                       MetricPresentation.respRate(result: r, today: p),
                       MetricPresentation.sleepEfficiency(result: r)]
            for x in all {
                guard let t = x.trueDelta, let shown = x.displayedDelta, let text = x.deltaText else {
                    return XCTFail("\(x.signal) missing delta at \(d)")
                }
                let step = pow(10.0, -Double(x.deltaDecimals))
                XCTAssertLessThanOrEqual(abs(shown - t), step / 2 + 1e-9, "\(x.signal) \(t)")
                let parsed = Double(text.replacingOccurrences(of: m, with: "-").replacingOccurrences(of: "+", with: ""))
                XCTAssertEqual(parsed ?? .nan, shown, accuracy: 1e-9, "\(x.signal) text \(text)")
            }
            // Tone from the true value: 2.04 bpm is unfavorable even though it displays "2.0".
            r.rhrDelta = 2.04
            XCTAssertEqual(MetricPresentation.rhr(result: r, today: p).tone, .unfavorable)
            XCTAssertEqual(MetricPresentation.rhr(result: r, today: p).deltaText, "+2.0")
            d += 0.013
        }
    }

    // Chart spans: three first scoring steps (two verdict bands for Sleep Quality).
    func testChartSpans() {
        XCTAssertEqual(MetricBands.chartSpan(.rhr, reference: nil), 6)
        XCTAssertEqual(MetricBands.chartSpan(.sleep, reference: nil), 1.5)
        XCTAssertEqual(MetricBands.chartSpan(.wristTemp, reference: nil) ?? 0, 0.6, accuracy: 1e-12)
        XCTAssertEqual(MetricBands.chartSpan(.respRate, reference: nil), 3)
        XCTAssertEqual(MetricBands.chartSpan(.sleepEfficiency, reference: nil) ?? 0, 0.12, accuracy: 1e-12)
        XCTAssertEqual(MetricBands.chartSpan(.spo2, reference: nil), 3)
        XCTAssertEqual(MetricBands.chartSpan(.sleepQuality, reference: nil), 30)
        XCTAssertEqual(MetricBands.chartSpan(.hrv, reference: 23.52) ?? 0, 3 * 0.05 * 23.52, accuracy: 1e-9)
        XCTAssertNil(MetricBands.chartSpan(.hrv, reference: nil), "relative step needs a reference")
        XCTAssertEqual(MetricBands.chartSpan(.trainingLoad, reference: 100) ?? 0, 60, accuracy: 1e-9)
        XCTAssertEqual(MetricBands.chartSpan(.strengthLoad, reference: 100) ?? 0, 60, accuracy: 1e-9)
        XCTAssertNil(MetricBands.chartSpan(.trainingLoad, reference: nil))
    }
}
