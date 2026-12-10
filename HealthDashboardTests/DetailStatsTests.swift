import XCTest
@testable import HealthDashboard

@MainActor
final class DetailStatsTests: XCTestCase {

    // 28 contiguous days 2026-11-08 ... 2026-12-05; day index i (0...27) has value i+1.
    private func days() -> [String] {
        (0..<28).map { i in
            let d = 8 + i                       // Nov 8 + i
            return d <= 30 ? String(format: "2026-11-%02d", d) : String(format: "2026-12-%02d", d - 30)
        }
    }

    func testSevenDayAvgExcludesLastDay() {
        let ds = days()
        XCTAssertEqual(ds.first, "2026-11-08"); XCTAssertEqual(ds.last, "2026-12-05")
        let s = WindowedStats.make(dayISOs: ds, values: (0..<28).map { Double($0 + 1) })
        // Window = 11-28...12-04 = values 21...27, mean (21+...+27)/7 = 168/7 = 24 (hand-checked).
        XCTAssertEqual(s.sevenDayAvg ?? 0, 24.0, accuracy: 1e-9)
        XCTAssertEqual(s.sevenDayN, 7)
        XCTAssertEqual(s.low, 1); XCTAssertEqual(s.high, 28); XCTAssertEqual(s.rangeN, 28)
    }

    func testRealNilDaysShrinkN() {
        let ds = days()
        var v: [Double?] = (0..<28).map { Double($0 + 1) }
        v[22] = nil; v[25] = nil               // values 23 and 26 missing from the window
        let s = WindowedStats.make(dayISOs: ds, values: v)
        // (168 - 23 - 26) / 5 = 23.8
        XCTAssertEqual(s.sevenDayAvg ?? 0, 23.8, accuracy: 1e-9)
        XCTAssertEqual(s.sevenDayN, 5)
        XCTAssertEqual(s.rangeN, 26)
    }

    func testMissingCalendarDayIsNotSkippedOver() {
        // A history that lacks 11-30 entirely: the window still spans calendar days, so n = 6.
        var ds = days(); var v: [Double?] = (0..<28).map { Double($0 + 1) }
        let idx = ds.firstIndex(of: "2026-11-30")!
        ds.remove(at: idx); v.remove(at: idx)
        let s = WindowedStats.make(dayISOs: ds, values: v)
        XCTAssertEqual(s.sevenDayN, 6)
    }

    func testTodayExcludedFromAverageButIncludedInRange() {
        let ds = days()
        var v: [Double?] = (0..<28).map { _ in 10.0 }
        v[27] = 100
        let s = WindowedStats.make(dayISOs: ds, values: v)
        XCTAssertEqual(s.sevenDayAvg ?? 0, 10.0, accuracy: 1e-9)
        XCTAssertEqual(s.high, 100)
    }

    func testEmpty() {
        let s = WindowedStats.make(dayISOs: [], values: [])
        XCTAssertNil(s.sevenDayAvg); XCTAssertEqual(s.sevenDayN, 0); XCTAssertEqual(s.rangeN, 0)
    }

    // MARK: Interpretation gated by tone

    private func text(_ metric: HealthMetric, _ d: MetricDisplay?) -> String {
        MetricDetailText.interpretation(metric: metric, display: d, formatBaseline: d?.baselineValue.map { metric.formatValue($0) })
    }

    private var today: DailyHealthPoint {
        var p = DailyHealthPoint(dayISO: "2026-12-05")
        p.restingHR = 64; p.hrvMS = 27; p.wristTempDeltaC = 36.0; p.respiratoryRate = 16
        return p
    }

    func testNeutralNeverClaimsContribution() {
        var r = ReadinessResult.empty; r.rhrDelta = 1.5           // inside +/-2: engine scores 0
        let t = text(.rhr, MetricPresentation.rhr(result: r, today: today))
        XCTAssertFalse(t.contains("contributing"), t)
        XCTAssertTrue(t.contains("not affecting"), t)
    }

    func testUnfavorableClaimsContribution() {
        var r = ReadinessResult.empty; r.rhrDelta = 3.0
        let t = text(.rhr, MetricPresentation.rhr(result: r, today: today))
        XCTAssertTrue(t.contains("contributing to today's readiness score"), t)
    }

    func testTempBelowBaselineIsNeutralText() {
        var r = ReadinessResult.empty; r.tempDelta = -0.5          // a drop is never scored
        let t = text(.wristTemp, MetricPresentation.wristTemp(result: r, today: today))
        XCTAssertFalse(t.contains("contributing"), t)
    }

    func testUnscoredSignalsSayNotCompared() {
        XCTAssertTrue(text(.trainingLoad, MetricPresentation.trainingLoad(today: today)).contains("not compared"))
        XCTAssertTrue(text(.strengthLoad, MetricPresentation.strengthLoad(today: today)).contains("not scored"))
        XCTAssertTrue(text(.spo2, MetricPresentation.spo2(today: today)).contains("not compared"))
    }

    func testNilDeltaMeansNoBaselineCopy() {
        let t = text(.rhr, MetricPresentation.rhr(result: .empty, today: today))
        XCTAssertTrue(t.hasPrefix("Not enough data"), t)
    }

    func testDetailDoesNotComputeItsOwnBaseline() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let s = try String(contentsOf: root.appendingPathComponent("HealthDashboard/Health/MetricDetailView.swift"), encoding: .utf8)
        XCTAssertFalse(s.contains("allTimeMin"))
        XCTAssertFalse(s.contains("Personal low"))
        XCTAssertFalse(s.contains("sorted[sorted.count / 2]"), "no local median baseline in the detail view")
    }
}
