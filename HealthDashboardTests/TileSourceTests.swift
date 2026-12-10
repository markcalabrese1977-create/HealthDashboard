import XCTest
@testable import HealthDashboard

final class TileSourceTests: XCTestCase {

    private func source(_ rel: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testContentViewTilesDoNotReadStoredSnapshotValues() throws {
        let s = try source("HealthDashboard/ContentView.swift")
        for banned in ["snapshot.restingHR", "snapshot.hrv", "snapshot.sleepHours"] {
            XCTAssertFalse(s.contains(banned), "ContentView must read history.last via MetricPresentation, not \(banned)")
        }
        XCTAssertFalse(s.contains("higherIsBetter"), "tile colour comes from MetricTone, not a local polarity flag")
    }

    func testProjectionBuiltFromHistoryLast() throws {
        let p = try source("HealthDashboard/Health/RefreshPipeline.swift")
        XCTAssertFalse(p.contains("rhr: snapshot"), "widget projection must use history.last")
        XCTAssertFalse(p.contains("hrv: snapshot"))
    }

    // MARK: DayCompleteness

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int) -> Date {
        var c = DateComponents(); c.year = y; c.month = m; c.day = d; c.hour = h
        return Calendar.current.date(from: c)!
    }

    func testTodayISO() {
        XCTAssertEqual(DayCompleteness.todayISO(now: date(2026, 12, 5, 9)), "2026-12-05")
    }

    func testCompleteness() {
        let now = date(2026, 12, 5, 9)
        XCTAssertFalse(DayCompleteness.isComplete(dayISO: "2026-12-05", now: now))
        XCTAssertTrue(DayCompleteness.isComplete(dayISO: "2026-12-04", now: now))
        XCTAssertTrue(DayCompleteness.isComplete(dayISO: nil, now: now))
    }

    func testSubtitle() {
        let now = date(2026, 12, 5, 9)
        XCTAssertEqual(DayCompleteness.subtitle("TRIMP score", dayISO: "2026-12-05", now: now), "TRIMP score · today so far")
        XCTAssertEqual(DayCompleteness.subtitle("TRIMP score", dayISO: "2026-12-04", now: now), "TRIMP score")
    }
}
