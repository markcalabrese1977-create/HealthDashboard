import XCTest
@testable import HealthDashboard

// The widget's verdict is current only when it is for the local day of the entry being rendered.
final class WidgetFreshnessTests: XCTestCase {

    private var ny: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()
    private let us = Locale(identifier: "en_US")

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, _ sec: Int = 0) -> Date {
        ny.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: sec))!
    }

    private func projection(verdictDay: String?, updatedAt: Date) -> WidgetProjection {
        WidgetProjection(truth: .yellow, flagCount: 2, rhr: 60, hrv: 40, sleepHours: 7,
                         rhrSeries: [60], hrvSeries: [40], sleepSeries: [7],
                         updatedAt: updatedAt, verdictDayISO: verdictDay)
    }

    // MARK: rule

    func testCurrentOnlyWhenTheVerdictIsForTheEntrysDay() {
        // Wed 2026-10-14. Verdict for Wed: current. For Tue: stale. Unknown day (legacy): stale.
        let now = date(2026, 10, 14, 9, 41)
        XCTAssertEqual(WidgetFreshness.state(projection: projection(verdictDay: "2026-10-14", updatedAt: now), at: now, calendar: ny), .current)
        XCTAssertEqual(WidgetFreshness.state(projection: projection(verdictDay: "2026-10-13", updatedAt: now), at: now, calendar: ny), .stale)
        XCTAssertEqual(WidgetFreshness.state(projection: projection(verdictDay: nil, updatedAt: now), at: now, calendar: ny), .stale,
                       "a nil verdict day is stale, with no fallback to updatedAt")
        XCTAssertEqual(WidgetFreshness.state(projection: nil, at: now, calendar: ny), .none)
    }

    func testANilVerdictDayIsStaleEvenWhenUpdatedAtIsToday() {
        let now = date(2026, 10, 14, 9, 41)
        let p = projection(verdictDay: nil, updatedAt: date(2026, 10, 14, 9, 0))
        XCTAssertEqual(WidgetFreshness.state(projection: p, at: now, calendar: ny), .stale)
    }

    func testTheDayBoundaryIsLocalMidnight() {
        let p = projection(verdictDay: "2026-10-14", updatedAt: date(2026, 10, 14, 7))
        XCTAssertEqual(WidgetFreshness.state(projection: p, at: date(2026, 10, 14, 23, 59, 59), calendar: ny), .current)
        XCTAssertEqual(WidgetFreshness.state(projection: p, at: date(2026, 10, 15, 0, 0, 0), calendar: ny), .stale)
    }

    // A manual edit just after midnight re-evaluates cached history that still ends yesterday and stamps
    // today's time on it. updatedAt says today; the verdict day says yesterday; the widget must say stale.
    func testAPostMidnightEditOnYesterdaysHistoryIsStaleDespiteATodayTimestamp() {
        let yesterday = ReadinessParityTests.point(day: 13)             // dayISO 2026-05-13
        let snapshot = SharedHealthSnapshot(restingHR: 60, hrv: 40, sleepHours: 7, sleepInBedHours: 7.5,
                                            updatedAt: ny.date(from: DateComponents(year: 2026, month: 5, day: 14, hour: 0, minute: 3))!,
                                            stepsToday: 0, activeEnergyTodayKcal: 0, exerciseMinutesToday: 0,
                                            standHoursToday: 0, workoutCountToday: 0)
        let p = WidgetProjection.make(readiness: .empty, snapshot: snapshot, history: [yesterday])
        XCTAssertEqual(p.verdictDayISO, "2026-05-13")
        XCTAssertEqual(WidgetFreshness.state(projection: p, at: snapshot.updatedAt, calendar: ny), .stale)
    }

    // MARK: midnight entry

    func testTheTimelineHasAnEntryNowAndOneAtTheNextLocalMidnight() {
        let now = date(2026, 10, 14, 21, 41)
        let dates = WidgetFreshness.entryDates(now: now, hasProjection: true, calendar: ny)
        XCTAssertEqual(dates, [now, date(2026, 10, 15, 0, 0, 0)])

        let p = projection(verdictDay: "2026-10-14", updatedAt: now)
        XCTAssertEqual(WidgetFreshness.state(projection: p, at: dates[0], calendar: ny), .current)
        XCTAssertEqual(WidgetFreshness.state(projection: p, at: dates[1], calendar: ny), .stale,
                       "the midnight entry renders the stale state")
    }

    func testNoProjectionHasOnlyTheEntryForNow() {
        let now = date(2026, 10, 14, 21, 41)
        XCTAssertEqual(WidgetFreshness.entryDates(now: now, hasProjection: false, calendar: ny), [now])
    }

    func testMidnightIsStrictlyAfterNowIncludingAtMidnightItself() {
        XCTAssertEqual(WidgetFreshness.nextMidnight(after: date(2026, 10, 14, 23, 59, 59), calendar: ny), date(2026, 10, 15))
        XCTAssertEqual(WidgetFreshness.nextMidnight(after: date(2026, 10, 15, 0, 0, 0), calendar: ny), date(2026, 10, 16))
    }

    func testMidnightFollowsDaylightSavingDays() {
        // 2026-03-08 is 23 hours in New York (spring forward), 2026-11-01 is 25 (fall back).
        let springStart = date(2026, 3, 8, 0, 0, 0)
        let springMidnight = WidgetFreshness.nextMidnight(after: springStart.addingTimeInterval(3600), calendar: ny)
        XCTAssertEqual(springMidnight, date(2026, 3, 9, 0, 0, 0))
        XCTAssertEqual(springMidnight.timeIntervalSince(springStart), 23 * 3600)

        let fallStart = date(2026, 11, 1, 0, 0, 0)
        let fallMidnight = WidgetFreshness.nextMidnight(after: fallStart.addingTimeInterval(3600), calendar: ny)
        XCTAssertEqual(fallMidnight, date(2026, 11, 2, 0, 0, 0))
        XCTAssertEqual(fallMidnight.timeIntervalSince(fallStart), 25 * 3600)
    }

    // MARK: projection

    func testAProjectionWrittenBeforeTheFieldExistedDecodesWithANilVerdictDay() throws {
        let p = projection(verdictDay: "2026-10-14", updatedAt: date(2026, 10, 14))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
        json.removeValue(forKey: "verdictDayISO")
        let legacy = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(WidgetProjection.self, from: legacy)
        XCTAssertNil(decoded.verdictDayISO)
        XCTAssertEqual(WidgetFreshness.state(projection: decoded, at: date(2026, 10, 14), calendar: ny), .stale)

        let roundTrip = try JSONDecoder().decode(WidgetProjection.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(roundTrip.verdictDayISO, "2026-10-14")
    }

    @MainActor
    func testThePipelineStampsTheLastEvaluatedDay() {
        var saved: WidgetProjection?
        let pipeline = RefreshPipeline(dependencies: .init(
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            loadSnapshot: { SharedHealthSnapshot(restingHR: 60, hrv: 40, sleepHours: 7, sleepInBedHours: 7.5, updatedAt: .distantPast,
                                                 stepsToday: 0, activeEnergyTodayKcal: 0, exerciseMinutesToday: 0,
                                                 standHoursToday: 0, workoutCountToday: 0) },
            saveSnapshot: { _ in }, saveHistory: { _ in }, loadManual: { .default },
            evaluate: { _, _ in .empty }, attachSleepQuality: { _, _, _ in },
            saveProjection: { saved = $0 }, sendWatch: { _ in true }, reloadTimelines: { }
        ))
        pipeline.ingest(points: [ReadinessParityTests.point(day: 27), ReadinessParityTests.point(day: 28)],
                        generation: 1, source: .observer)
        XCTAssertEqual(saved?.verdictDayISO, "2026-05-28")
    }

    // MARK: labels

    func testTheCurrentLabelShowsTheTimeOfTheLastWrite() throws {
        let p = projection(verdictDay: "2026-10-14", updatedAt: date(2026, 10, 14, 21, 41))
        let label = try XCTUnwrap(WidgetFreshness.asOfLabel(projection: p, state: .current, calendar: ny, locale: us))
        XCTAssertTrue(label.hasPrefix("as of 9:41"), label)
        XCTAssertFalse(label.contains("Wed"), label)
    }

    func testTheStaleLabelNamesTheVerdictDayAndShowsTheTimeOnlyOnThatDay() throws {
        // Written the same day as the verdict (Tue 13th): day and time.
        let sameDay = projection(verdictDay: "2026-10-13", updatedAt: date(2026, 10, 13, 21, 41))
        let a = try XCTUnwrap(WidgetFreshness.asOfLabel(projection: sameDay, state: .stale, calendar: ny, locale: us))
        XCTAssertTrue(a.hasPrefix("as of Tue 9:41"), a)

        // Written after midnight on yesterday's verdict: only the verdict's weekday, no misleading time.
        let postMidnight = projection(verdictDay: "2026-10-13", updatedAt: date(2026, 10, 14, 0, 3))
        XCTAssertEqual(WidgetFreshness.asOfLabel(projection: postMidnight, state: .stale, calendar: ny, locale: us), "as of Tue")
    }

    func testTheStaleLabelForALegacyProjectionShowsTheLastWrite() throws {
        let legacy = projection(verdictDay: nil, updatedAt: date(2026, 10, 13, 21, 41))
        let label = try XCTUnwrap(WidgetFreshness.asOfLabel(projection: legacy, state: .stale, calendar: ny, locale: us))
        XCTAssertTrue(label.hasPrefix("as of Tue 9:41"), label)
    }

    func testNoProjectionHasNoLabel() {
        XCTAssertNil(WidgetFreshness.asOfLabel(projection: nil, state: .none, calendar: ny, locale: us))
    }
}
