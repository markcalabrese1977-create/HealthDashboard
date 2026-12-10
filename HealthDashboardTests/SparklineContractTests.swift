import XCTest
@testable import HealthDashboard

// Commit 4b: the shared sparkline contract. x by calendar slot, the line breaks at nil, no compression,
// minimum y-span, and day alignment of history into slots.
@MainActor
final class SparklineContractTests: XCTestCase {

    // MARK: Layout

    func testXIsBySlotAndMissingDayLeavesAGapNotACompression() throws {
        // 7 slots, day 3 missing. Slot x = i/6 regardless of the gap.
        let layout = try XCTUnwrap(SparklineLayout.make(values: [60, 61, 62, nil, 64, 65, 66], minSpan: nil, gaps: .breakLine))
        XCTAssertEqual(layout.segments.count, 2, "the line breaks at the nil slot")
        XCTAssertEqual(layout.segments[0].map(\.x), [0, 1.0 / 6, 2.0 / 6])
        XCTAssertEqual(layout.segments[1].map(\.x), [4.0 / 6, 5.0 / 6, 1.0], "day 4 is still at 4/6, not pulled left")
    }

    func testBridgeModeConnectsAcrossTheGap() throws {
        let layout = try XCTUnwrap(SparklineLayout.make(values: [60, nil, nil, 64], minSpan: nil, gaps: .bridge))
        XCTAssertEqual(layout.segments.count, 1)
        XCTAssertEqual(layout.segments[0].map(\.x), [0, 1])
    }

    func testIsolatedPointIsItsOwnSegment() throws {
        let layout = try XCTUnwrap(SparklineLayout.make(values: [60, 61, nil, 63, nil, 65, 66], minSpan: nil, gaps: .breakLine))
        XCTAssertEqual(layout.segments.map(\.count), [2, 1, 2])
    }

    func testFewerThanTwoReadingsHasNoLayout() {
        XCTAssertNil(SparklineLayout.make(values: [nil, 60, nil], minSpan: nil, gaps: .breakLine))
        XCTAssertNil(SparklineLayout.make(values: [], minSpan: nil, gaps: .breakLine))
    }

    func testMinimumSpanCentersNarrowData() throws {
        // RHR: 62..63 is a 1 bpm range, below the 6 bpm minimum.
        let layout = try XCTUnwrap(SparklineLayout.make(values: [62, 63, 62, 63], minSpan: 6, gaps: .breakLine))
        XCTAssertEqual(layout.hi - layout.lo, 6, accuracy: 1e-9)
        XCTAssertEqual((layout.hi + layout.lo) / 2, 62.5, accuracy: 1e-9)
        // A 1 bpm move now covers a sixth of the height, not all of it.
        let ys = layout.segments.flatMap { $0 }.map(\.y)
        XCTAssertEqual((ys.max()! - ys.min()!), 1.0 / 6, accuracy: 1e-9)
    }

    func testWideDataIsUntouchedByMinimumSpan() throws {
        let narrow = try XCTUnwrap(SparklineLayout.make(values: [58, 70], minSpan: nil, gaps: .breakLine))
        let spanned = try XCTUnwrap(SparklineLayout.make(values: [58, 70], minSpan: 6, gaps: .breakLine))
        XCTAssertEqual(narrow, spanned)
        XCTAssertEqual(narrow.lo, 58); XCTAssertEqual(narrow.hi, 70)
    }

    func testBaselineLineUsesTheSameWindow() throws {
        let present: [Double] = [62, 63]
        let w = try XCTUnwrap(SparklineLayout.window(present: present, minSpan: 6))
        let layout = try XCTUnwrap(SparklineLayout.make(values: [62, 63], minSpan: 6, gaps: .breakLine))
        XCTAssertEqual(w.lo, layout.lo); XCTAssertEqual(w.hi, layout.hi)
        XCTAssertEqual(SparklineLayout.y(62.5, lo: w.lo, hi: w.hi), 0.5, accuracy: 1e-9)
    }

    // MARK: Day alignment

    private func point(_ day: String, rhr: Double?) -> DailyHealthPoint {
        var p = DailyHealthPoint(dayISO: day); p.restingHR = rhr; return p
    }

    func testAlignedHasOneSlotPerCalendarDayEndingAtTheLastDay() {
        // 12-03 is absent from history entirely; 12-04 has a point but no value.
        let pts = [point("2026-12-01", rhr: 60), point("2026-12-02", rhr: 61),
                   point("2026-12-04", rhr: nil), point("2026-12-05", rhr: 64)]
        let s = DaySeries.aligned(pts, days: 5) { $0.restingHR }
        XCTAssertEqual(s.count, 5)
        XCTAssertEqual(s, [60, 61, nil, nil, 64])    // 12-01 ... 12-05
    }

    func testAlignedAcrossMonthAndYearBoundaries() {
        let pts = [point("2026-12-31", rhr: 60), point("2027-01-02", rhr: 62)]
        XCTAssertEqual(DaySeries.aligned(pts, days: 4) { $0.restingHR }, [nil, 60, nil, 62])
    }

    func testAlignedIsEmptyWithoutPoints() {
        XCTAssertEqual(DaySeries.aligned([], days: 7) { $0.restingHR }, [])
    }

    func testCaptionAndAccessibilityLabelStateTheWindow() {
        XCTAssertEqual(DaySeries.caption(days: 28, endISO: "2026-12-05"), "28 days · Nov 8–Dec 5")
        XCTAssertEqual(DaySeries.caption(days: 7, endISO: nil), "7 days")
        XCTAssertEqual(DaySeries.accessibilityLabel(name: "Resting HR", days: 7, latest: "64"),
                       "Resting HR, last 7 days, latest 64")
    }
}
