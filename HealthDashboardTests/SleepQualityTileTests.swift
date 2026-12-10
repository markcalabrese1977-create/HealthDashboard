import XCTest
@testable import HealthDashboard

// Commit 2 of ui-consistency: one Sleep tile identity from launch through refresh.
@MainActor
final class SleepQualityTileTests: XCTestCase {

    private func result(composite: Double, verdict: SleepQualityVerdict) -> SleepQualityResult {
        var r = SleepQualityResult.unavailable
        r.composite = composite
        r.verdict = verdict
        r.message = "Test night."
        return r
    }

    private func point(day: String, composite: Double?) -> DailyHealthPoint {
        var p = DailyHealthPoint(dayISO: day)
        p.sleepCompositeScore = composite
        return p
    }

    override func setUp() {
        super.setUp()
        UserDefaults(suiteName: SharedStore.appGroupID)?.removeObject(forKey: SharedStore.sleepQualityKey)
    }

    override func tearDown() {
        UserDefaults(suiteName: SharedStore.appGroupID)?.removeObject(forKey: SharedStore.sleepQualityKey)
        super.tearDown()
    }

    // The 'Sleep Quality' -> 'Sleep Eff' flip: launch (no attached result) and post-refresh must agree.
    func testLaunchAndPostRefreshShowTheSameTile() {
        let night = point(day: "2026-12-05", composite: 78)
        let launch = SleepQualityTileModel.make(sleepQuality: nil, lastPoint: night)
        let refreshed = SleepQualityTileModel.make(sleepQuality: result(composite: 78.2, verdict: .good), lastPoint: night)
        XCTAssertEqual(launch, refreshed)
        XCTAssertEqual(launch.value, "78")
        XCTAssertEqual(launch.subtitle, "Good")
        XCTAssertEqual(SleepQualityTileModel.title, "Sleep Quality")
    }

    func testNoCompositeShowsDashNotAnotherMetric() {
        let m = SleepQualityTileModel.make(sleepQuality: nil, lastPoint: point(day: "2026-12-05", composite: nil))
        XCTAssertEqual(m.value, "—")
        XCTAssertEqual(m.subtitle, "No score yet")
        let none = SleepQualityTileModel.make(sleepQuality: nil, lastPoint: nil)
        XCTAssertEqual(none.value, "—")
    }

    func testUnavailableResultShowsDash() {
        let m = SleepQualityTileModel.make(sleepQuality: .unavailable, lastPoint: point(day: "d", composite: 90))
        XCTAssertEqual(m.value, "—")
        XCTAssertEqual(m.subtitle, "No sleep data to score")
    }

    // The shared mapping must equal the engine's own constants at every boundary.
    func testVerdictMappingMatchesEngineConstants() {
        XCTAssertEqual(SleepQualityEngine.verdictExcellent, 85)
        XCTAssertEqual(SleepQualityEngine.verdictGood, 70)
        XCTAssertEqual(SleepQualityEngine.verdictFair, 55)
        for (c, v) in [(100.0, SleepQualityVerdict.excellent), (85, .excellent), (84.9, .good), (70, .good),
                       (69.9, .fair), (55, .fair), (54.9, .poor), (0, .poor)] {
            XCTAssertEqual(SleepQualityVerdict.from(composite: c), v, "composite \(c)")
        }
    }

    func testStoreRoundTripIsKeyedByDay() {
        let r = result(composite: 66, verdict: .fair)
        SharedStore.saveSleepQuality(r, dayISO: "2026-12-05")
        XCTAssertEqual(SharedStore.loadSleepQuality(forDayISO: "2026-12-05"), r)
        XCTAssertNil(SharedStore.loadSleepQuality(forDayISO: "2026-12-06"), "never another day's result")
        XCTAssertNil(SharedStore.loadSleepQuality(forDayISO: nil))
        let newer = result(composite: 91, verdict: .excellent)
        SharedStore.saveSleepQuality(newer, dayISO: "2026-12-06")
        XCTAssertEqual(SharedStore.loadSleepQuality(forDayISO: "2026-12-06"), newer)
    }

    func testRestoreFillsOnlyAMissingResult() {
        let history = [point(day: "2026-12-04", composite: 70), point(day: "2026-12-05", composite: 78)]
        let stored = result(composite: 78.2, verdict: .good)
        var seenDay: String?
        let bare = ReadinessResult.empty
        let restored = LiveEvaluationPolicy.restoringSleepQuality(bare, history: history) { day in
            seenDay = day
            return stored
        }
        XCTAssertEqual(seenDay, "2026-12-05")
        XCTAssertEqual(restored.sleepQuality, stored)

        var already = ReadinessResult.empty
        let attached = result(composite: 50, verdict: .poor)
        already.sleepQuality = attached
        let kept = LiveEvaluationPolicy.restoringSleepQuality(already, history: history) { _ in stored }
        XCTAssertEqual(kept.sleepQuality, attached, "an attached result is never overwritten")
    }
}
