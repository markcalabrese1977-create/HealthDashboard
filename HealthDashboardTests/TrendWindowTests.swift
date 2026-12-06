import XCTest
@testable import HealthDashboard

@MainActor
final class TrendWindowTests: XCTestCase {

    // 2026-11-28 ... 2026-12-05 (8 days). Values 1...8.
    private let isos = ["2026-11-28","2026-11-29","2026-11-30","2026-12-01","2026-12-02","2026-12-03","2026-12-04","2026-12-05"]

    func testAvgAndRangeExcludeLatestDay() {
        let w = TrendWindow.make(dayISOs: isos, values: (1...8).map { Double($0) })
        // Prior 7 days = 1...7: mean 4 (hand-checked), range 1-7, n 7. Latest (8) is not in them.
        XCTAssertEqual(w.avg ?? 0, 4.0, accuracy: 1e-9)
        XCTAssertEqual(w.min, 1); XCTAssertEqual(w.max, 7); XCTAssertEqual(w.n, 7)
        XCTAssertEqual(w.latest, 8)
        XCTAssertEqual(w.slots.compactMap { $0 }, [2,3,4,5,6,7,8])
        XCTAssertEqual(w.latestIndex, 6)
    }

    func testPartialTodayIsNotInAverage() {
        var v: [Double?] = [10,10,10,10,10,10,10, 3000]    // steps so far today: a huge outlier either way
        let w = TrendWindow.make(dayISOs: isos, values: v)
        XCTAssertEqual(w.avg ?? 0, 10, accuracy: 1e-9)
        v[7] = 0
        XCTAssertEqual(TrendWindow.make(dayISOs: isos, values: v).avg ?? 0, 10, accuracy: 1e-9)
    }

    func testNilDayShrinksN() {
        var v: [Double?] = (1...8).map { Double($0) }
        v[2] = nil
        let w = TrendWindow.make(dayISOs: isos, values: v)
        // (1+2+4+5+6+7)/6 = 25/6
        XCTAssertEqual(w.avg ?? 0, 25.0 / 6.0, accuracy: 1e-9)
        XCTAssertEqual(w.n, 6)
        XCTAssertNil(w.slots[1], "the gap stays a gap (slot for 11-30)")
    }

    func testLatestMissingTodayReportsEarlierIndex() {
        var v: [Double?] = (1...8).map { Double($0) }
        v[7] = nil
        let w = TrendWindow.make(dayISOs: isos, values: v)
        XCTAssertEqual(w.latest, 7)
        XCTAssertEqual(w.latestIndex, 5)
    }

    func testDayISOOffset() {
        XCTAssertEqual(DaySeries.dayISO(offset: -6, from: "2026-12-05"), "2026-11-29")
        XCTAssertEqual(DaySeries.dayISO(offset: 0, from: "2026-12-05"), "2026-12-05")
    }

    func testTrendsCardHasNoDeltaAndNoDerivedTempDelta() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let s = try String(contentsOf: root.appendingPathComponent("HealthDashboard/ContentView.swift"), encoding: .utf8)
        for banned in ["Vs median", "deltaVsBaseline", "Wrist Temp Δ", "baselineMedian"] {
            XCTAssertFalse(s.contains(banned), banned)
        }
    }
}
