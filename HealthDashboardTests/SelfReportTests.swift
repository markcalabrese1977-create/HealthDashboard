import XCTest
@testable import HealthDashboard

@MainActor
final class SelfReportTests: XCTestCase {

    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func date(_ iso: String, hour: Int, minute: Int = 0) -> Date {
        let p = iso.split(separator: "-").compactMap { Int($0) }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: hour, minute: minute))!
    }

    private func rated(_ m: MorningReadiness) -> DailySelfReport {
        DailySelfReport(morningReadiness: m.rawValue, ratedAt: Date())
    }

    private var emptySnap: SharedHealthSnapshot {
        SharedHealthSnapshot(restingHR: 60, hrv: 40, sleepHours: 7.0, sleepInBedHours: 7.5, updatedAt: Date(),
                             stepsToday: 0, activeEnergyTodayKcal: 0, exerciseMinutesToday: 0,
                             standHoursToday: 0, workoutCountToday: 0)
    }

    private var savedStore: Data?
    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }

    override func setUp() {
        super.setUp()
        savedStore = suite?.data(forKey: SelfReportStore.key)
        suite?.removeObject(forKey: SelfReportStore.key)
    }
    override func tearDown() {
        if let savedStore { suite?.set(savedStore, forKey: SelfReportStore.key) }
        else { suite?.removeObject(forKey: SelfReportStore.key) }
        super.tearDown()
    }

    // MARK: gate

    func testGateIsShownWhenUnratedAndNotOnceRatedOrSkipped() {
        let now = date("2026-12-07", hour: 9)
        XCTAssertTrue(SelfReportGate.isWithheld(now: now, reports: [:], calendar: cal))
        XCTAssertFalse(SelfReportGate.isWithheld(now: now, reports: ["2026-12-07": rated(.ready)], calendar: cal))
        XCTAssertFalse(SelfReportGate.isWithheld(now: now, reports: ["2026-12-07": rated(.skipped)], calendar: cal))
        // A session-only entry (no morning rating) does not open the gate.
        XCTAssertTrue(SelfReportGate.isWithheld(now: now, reports: ["2026-12-07": DailySelfReport(sessionRating: "strong")], calendar: cal))
    }

    func testDayRolloverRegatesTheNewDay() {
        let reports = ["2026-12-07": rated(.ready)]
        XCTAssertFalse(SelfReportGate.isWithheld(now: date("2026-12-07", hour: 22), reports: reports, calendar: cal))
        XCTAssertTrue(SelfReportGate.isWithheld(now: date("2026-12-08", hour: 6), reports: reports, calendar: cal))
    }

    func testNightGuardBothSidesOfTheBoundary() {
        XCTAssertEqual(SelfReportGate.selfReportGateStartHour, 4)
        let before = date("2026-12-08", hour: 3, minute: 59)
        let at = date("2026-12-08", hour: 4, minute: 0)
        XCTAssertTrue(SelfReportGate.isNightWindow(before, calendar: cal))
        XCTAssertFalse(SelfReportGate.isNightWindow(at, calendar: cal))
        XCTAssertFalse(SelfReportGate.isWithheld(now: before, reports: [:], calendar: cal))   // nothing withheld at night
        XCTAssertTrue(SelfReportGate.isWithheld(now: at, reports: [:], calendar: cal))
        XCTAssertFalse(SelfReportGate.acceptsMorning(now: before, reports: [:], calendar: cal))
        XCTAssertTrue(SelfReportGate.acceptsMorning(now: at, reports: [:], calendar: cal))
    }

    func testMorningRatingIsRejectedInTheNightWindowAndWriteOnceAfter() {
        XCTAssertFalse(SelfReportStore.setMorning(.ready, now: date("2026-12-08", hour: 3, minute: 59), calendar: cal))
        XCTAssertTrue(SelfReportStore.load().isEmpty)
        XCTAssertTrue(SelfReportStore.setMorning(.holdBack, now: date("2026-12-08", hour: 6), calendar: cal))
        XCTAssertFalse(SelfReportStore.setMorning(.ready, now: date("2026-12-08", hour: 7), calendar: cal))
        XCTAssertEqual(SelfReportStore.load()["2026-12-08"]?.morning, .holdBack)
        XCTAssertNotNil(SelfReportStore.load()["2026-12-08"]?.ratedAt)
    }

    /// S2: the manual session rating is gone. A stored one still decodes and survives a morning write.
    func testStoredSessionRatingStillDecodesAndSurvivesAMorningWrite() {
        let json = #"{"2026-12-07":{"sessionRating":"strong"}}"#
        suite?.set(Data(json.utf8), forKey: SelfReportStore.key)
        XCTAssertEqual(SelfReportStore.load()["2026-12-07"]?.session, .strong)
        XCTAssertTrue(SelfReportStore.setMorning(.ready, now: date("2026-12-07", hour: 9), calendar: cal))
        let r = SelfReportStore.load()["2026-12-07"]
        XCTAssertEqual(r?.session, .strong)
        XCTAssertEqual(r?.morning, .ready)
    }

    func testMorningWriteNeverWritesASessionRating() {
        XCTAssertTrue(SelfReportStore.setMorning(.ready, now: date("2026-12-07", hour: 9), calendar: cal))
        let r = SelfReportStore.load()["2026-12-07"]
        XCTAssertNil(r?.sessionRating)
        XCTAssertNil(r?.sessionRatedAt)
    }

    // MARK: night guard at render time (projection carries the true rated state)

    func testProjectionStateIsFalseWhenUnratedAtAnyHour() {
        for h in [2, 3, 4, 10, 23] {
            XCTAssertFalse(SelfReportGate.todayRevealedState(now: date("2026-12-08", hour: h), reports: [:], calendar: cal),
                           "unrated at \(h):00 must carry false")
        }
        XCTAssertTrue(SelfReportGate.todayRevealedState(now: date("2026-12-08", hour: 10),
                                                        reports: ["2026-12-08": rated(.ready)], calendar: cal))
        XCTAssertTrue(SelfReportGate.todayRevealedState(now: date("2026-12-08", hour: 10),
                                                        reports: ["2026-12-08": rated(.skipped)], calendar: cal))
    }

    func testLivePipelineDependencyWritesFalseAtTwoAmUnrated() {
        let twoAm = Calendar.current.date(bySettingHour: 2, minute: 0, second: 0, of: Date())!
        XCTAssertFalse(RefreshPipeline.Dependencies.live.todayRevealed(twoAm))
    }

    func testProjectionWrittenAtTwoAmUnratedIsShownAt0359AndWithheldAt0400() {
        let written = makeProjection(todayRevealed: SelfReportGate.todayRevealedState(
            now: date("2026-12-08", hour: 2), reports: [:], calendar: cal))
        XCTAssertEqual(written.todayRevealed, false)
        let at0359 = date("2026-12-08", hour: 3, minute: 59)
        let at0400 = date("2026-12-08", hour: 4, minute: 0)
        XCTAssertFalse(SelfReportRevealRule.isWithheld(todayRevealed: written.todayRevealed, at: at0359, calendar: cal))
        XCTAssertTrue(SelfReportRevealRule.isWithheld(todayRevealed: written.todayRevealed, at: at0400, calendar: cal))
        // Revealed and legacy (nil) states are never withheld.
        XCTAssertFalse(SelfReportRevealRule.isWithheld(todayRevealed: true, at: at0400, calendar: cal))
        XCTAssertFalse(SelfReportRevealRule.isWithheld(todayRevealed: nil, at: at0400, calendar: cal))
    }

    func testTimelineHasAnEntryAtTheGateStart() {
        XCTAssertEqual(SelfReportRevealRule.selfReportGateStartHour, SelfReportGate.selfReportGateStartHour)
        XCTAssertEqual(SelfReportRevealRule.nextGateStart(after: date("2026-12-08", hour: 2), calendar: cal),
                       date("2026-12-08", hour: 4))
        XCTAssertEqual(SelfReportRevealRule.nextGateStart(after: date("2026-12-08", hour: 4), calendar: cal),
                       date("2026-12-09", hour: 4), "strictly after")
        // 02:00: now, 04:00, midnight, the next 04:00.
        XCTAssertEqual(SelfReportRevealRule.timelineDates(now: date("2026-12-08", hour: 2), hasProjection: true, calendar: cal),
                       [date("2026-12-08", hour: 2), date("2026-12-08", hour: 4),
                        date("2026-12-09", hour: 0), date("2026-12-09", hour: 4)])
        // 10:00: now, midnight, tomorrow 04:00.
        XCTAssertEqual(SelfReportRevealRule.timelineDates(now: date("2026-12-08", hour: 10), hasProjection: true, calendar: cal),
                       [date("2026-12-08", hour: 10), date("2026-12-09", hour: 0), date("2026-12-09", hour: 4)])
        XCTAssertEqual(SelfReportRevealRule.timelineDates(now: date("2026-12-08", hour: 10), hasProjection: false, calendar: cal),
                       [date("2026-12-08", hour: 10)])
    }

    // MARK: store decode

    func testOldAndPartialStoresDecode() throws {
        XCTAssertTrue(SelfReportStore.load().isEmpty)                       // no key at all
        let json = #"{"2026-12-01":{"morningReadiness":"ready"},"2026-12-02":{},"2026-12-03":{"sessionRating":"poor"}}"#
        suite?.set(Data(json.utf8), forKey: SelfReportStore.key)
        let s = SelfReportStore.load()
        XCTAssertEqual(s["2026-12-01"]?.morning, .ready)
        XCTAssertNil(s["2026-12-01"]?.ratedAt)
        XCTAssertEqual(s["2026-12-02"], DailySelfReport())
        XCTAssertEqual(s["2026-12-03"]?.session, .poor)
    }

    func testUnknownRawValueSurvivesAReadModifyWrite() throws {
        let json = #"{"2026-12-01":{"morningReadiness":"someFutureCase","sessionRating":"strong"}}"#
        suite?.set(Data(json.utf8), forKey: SelfReportStore.key)
        XCTAssertNil(SelfReportStore.load()["2026-12-01"]?.morning)         // unknown: no typed value...
        XCTAssertTrue(SelfReportStore.setMorning(.ready, now: date("2026-12-02", hour: 9), calendar: cal))
        XCTAssertEqual(SelfReportStore.load()["2026-12-01"]?.morningReadiness, "someFutureCase")   // ...but kept
        XCTAssertEqual(SelfReportStore.load()["2026-12-01"]?.sessionRating, "strong")
    }

    func testNoThirtyDayCap() {
        var all: [String: DailySelfReport] = [:]
        for d in 1...28 { all[String(format: "2026-11-%02d", d)] = rated(.ready) }
        for d in 1...19 { all[String(format: "2026-12-%02d", d)] = rated(.holdBack) }
        suite?.set(try! JSONEncoder().encode(all), forKey: SelfReportStore.key)
        XCTAssertTrue(SelfReportStore.setMorning(.ready, now: date("2026-12-20", hour: 9), calendar: cal))
        XCTAssertEqual(SelfReportStore.load().count, 48)
    }

    // MARK: projection / payload

    private func makeProjection(todayRevealed: Bool?) -> WidgetProjection {
        WidgetProjection.make(readiness: .empty, snapshot: emptySnap, history: [], todayRevealed: todayRevealed)
    }

    func testProjectionAndPayloadCarryTheWithheldState() throws {
        XCTAssertEqual(makeProjection(todayRevealed: false).todayRevealed, false)
        XCTAssertEqual(makeProjection(todayRevealed: true).todayRevealed, true)
        XCTAssertNil(makeProjection(todayRevealed: nil).todayRevealed)
        XCTAssertEqual(makeProjection(todayRevealed: false).with(todayRevealed: true).todayRevealed, true)

        var payload = WatchPayload(result: .empty, last7Days: [], updatedAt: Date())
        payload.todayRevealed = false
        let back = try JSONDecoder().decode(WatchPayload.self, from: JSONEncoder().encode(payload))
        XCTAssertEqual(back.todayRevealed, false)
    }

    func testOldProjectionAndPayloadJSONDecodeAsRevealed() throws {
        var pj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(makeProjection(todayRevealed: false))) as! [String: Any]
        pj.removeValue(forKey: "todayRevealed")
        let proj = try JSONDecoder().decode(WidgetProjection.self, from: JSONSerialization.data(withJSONObject: pj))
        XCTAssertNil(proj.todayRevealed)

        var wj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(WatchPayload(result: .empty, last7Days: [], updatedAt: Date()))) as! [String: Any]
        wj.removeValue(forKey: "todayRevealed")
        let payload = try JSONDecoder().decode(WatchPayload.self, from: JSONSerialization.data(withJSONObject: wj))
        XCTAssertNil(payload.todayRevealed)
    }

    // MARK: match direction and displayed truth

    func testMismatchDirection() {
        XCTAssertEqual(SelfReportMatch.direction(rating: .ready, displayed: .green), .match)
        XCTAssertEqual(SelfReportMatch.direction(rating: .holdBack, displayed: .yellow), .match)
        XCTAssertEqual(SelfReportMatch.direction(rating: .takeItEasy, displayed: .red), .match)
        XCTAssertEqual(SelfReportMatch.direction(rating: .ready, displayed: .red), .dashboardHarsher)
        XCTAssertEqual(SelfReportMatch.direction(rating: .holdBack, displayed: .red), .dashboardHarsher)
        XCTAssertEqual(SelfReportMatch.direction(rating: .takeItEasy, displayed: .green), .dashboardSofter)
        XCTAssertEqual(SelfReportMatch.direction(rating: .holdBack, displayed: .green), .dashboardSofter)
        XCTAssertNil(SelfReportMatch.direction(rating: .skipped, displayed: .green))
    }

    private func record(_ d: String, _ truth: ReadinessStatus, recoveryTruth: ReadinessStatus? = nil) -> DailyVerdictRecord {
        DailyVerdictRecord(dateISO: d, rawTotal: 0, rawRecovery: 0, rawTruth: truth, rawRecoveryTruth: recoveryTruth ?? truth)
    }

    func testTruthsUseDisplayedTruthResolveWithThePreviousDay() throws {
        // Raw green, yesterday yellow by recovery: displayed is held at yellow.
        let log = [record("2026-12-06", .yellow), record("2026-12-07", .green)]
        let t = try XCTUnwrap(SelfReportReveal.truths(for: "2026-12-07", log: log))
        XCTAssertEqual(t.raw, .green)
        XCTAssertEqual(t.displayed, .yellow)
        // Raw green, yesterday green: confirmed.
        let t2 = try XCTUnwrap(SelfReportReveal.truths(for: "2026-12-07", log: [record("2026-12-06", .green), record("2026-12-07", .green)]))
        XCTAssertEqual(t2.displayed, .green)
        XCTAssertNil(SelfReportReveal.truths(for: "2026-12-08", log: log))
        XCTAssertEqual(SelfReportGate.previousDayISO(of: "2026-12-01"), "2026-11-30")
    }

    func testRevealLineWording() {
        var r = rated(.ready)
        r.revealedDisplayed = "yellow"; r.revealedRaw = "green"; r.revealedTotal = 1; r.revealedAt = Date()
        XCTAssertEqual(SelfReportReveal.line(report: r), "You: Ready · Dashboard: \(ReadinessStatus.yellow.title)")
        XCTAssertEqual(SelfReportReveal.line(report: rated(.holdBack)), "You: Hold back")
        var skipped = rated(.skipped)
        skipped.revealedDisplayed = "yellow"
        XCTAssertNil(SelfReportReveal.line(report: skipped))
        XCTAssertNil(SelfReportReveal.line(report: nil))
    }

    // MARK: dump

    func testDumpLineShowsBothTruthsLocalTimeLateMarkerAndSession() {
        let log = [record("2026-12-06", .yellow), record("2026-12-07", .green)]
        var r = rated(.ready)
        r.ratedAt = date("2026-12-07", hour: 13, minute: 5)
        r.sessionRating = "strong"
        let line = SelfReportReveal.dumpLine(dateISO: "2026-12-07", report: r, log: log, calendar: cal)
        XCTAssertTrue(line.contains("2026-12-07"), line)
        XCTAssertTrue(line.contains("rating=ready"), line)
        XCTAssertTrue(line.contains("13:05"), line)
        XCTAssertTrue(line.contains("LATE"), line)
        XCTAssertTrue(line.contains("displayed=yellow raw=green"), line)           // displayed first
        XCTAssertTrue(line.contains("dashboard harsher"), line)
        XCTAssertFalse(line.contains("session="), line)    // S2: the session column is gone

        var early = rated(.holdBack)
        early.ratedAt = date("2026-12-07", hour: 11, minute: 59)
        let l2 = SelfReportReveal.dumpLine(dateISO: "2026-12-07", report: early, log: log, calendar: cal)
        XCTAssertFalse(l2.contains("LATE"), l2)
        XCTAssertTrue(l2.contains("match"), l2)

        let l3 = SelfReportReveal.dumpLine(dateISO: "2026-12-07", report: rated(.skipped), log: log, calendar: cal)
        XCTAssertTrue(l3.contains("rating=skipped"), l3)
        XCTAssertFalse(l3.contains("session="), l3)
    }

    // MARK: engine keeps running while gated; direct Watch send

    private func pipeline(now: Date, projections: Box<[WidgetProjection]>, sends: Box<[WatchPayload]>,
                          evaluated: Box<Int>) -> RefreshPipeline {
        var deps = RefreshPipeline.Dependencies(
            now: { now },
            loadSnapshot: { [emptySnap] in emptySnap },
            saveSnapshot: { _ in },
            saveHistory: { _ in },
            loadManual: { .default },
            evaluate: { h, m in evaluated.value += 1; return ReadinessEngine.evaluate(history: h, manual: m) },
            attachSleepQuality: { _, _, _ in },
            saveProjection: { projections.value.append($0) },
            sendWatch: { sends.value.append($0); return true },
            reloadTimelines: { }
        )
        deps.todayRevealed = { !SelfReportGate.isWithheld(now: $0, reports: SelfReportStore.load(), calendar: .current) }
        deps.captureReveal = RefreshPipeline.Dependencies.live.captureReveal   // the live wiring, not a test double
        return RefreshPipeline(dependencies: deps)
    }

    final class Box<T> { var value: T; init(_ v: T) { value = v } }

    private var daytimeToday: Date { Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date())! }

    func testRefreshWhileUnratedStillEvaluatesLogsSignalScoresAndWritesTheProjectionWithheld() throws {
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        let projections = Box<[WidgetProjection]>([]), sends = Box<[WatchPayload]>([]), evaluated = Box(0)
        let p = pipeline(now: daytimeToday, projections: projections, sends: sends, evaluated: evaluated)
        let f = ReadinessParityTests.fixtures[0]
        _ = p.ingest(points: f.history, generation: nil, source: .foreground)

        XCTAssertEqual(evaluated.value, 1)
        let todayISO = SelfReportGate.dayISO(Date(), calendar: .current)
        let rec = try XCTUnwrap(SharedStore.loadVerdictLog().first { $0.dateISO == todayISO }, "today's record not written")
        XCTAssertNotNil(rec.signalScores)
        XCTAssertEqual(projections.value.last?.todayRevealed, false)
        XCTAssertEqual(sends.value.last?.todayRevealed, false)
    }

    func testRatingRepublishesAndSendsTheWatchPayloadDirectly() throws {
        let projections = Box<[WidgetProjection]>([]), sends = Box<[WatchPayload]>([]), evaluated = Box(0)
        let p = pipeline(now: daytimeToday, projections: projections, sends: sends, evaluated: evaluated)
        _ = p.ingest(points: ReadinessParityTests.fixtures[0].history, generation: nil, source: .foreground)
        let sendsBefore = sends.value.count
        XCTAssertEqual(sends.value.last?.todayRevealed, false)

        XCTAssertTrue(SelfReportStore.setMorning(.ready, now: daytimeToday, calendar: .current))
        p.republishSelfReport()

        XCTAssertEqual(sends.value.count, sendsBefore + 1, "the rating must trigger a Watch send of its own")
        XCTAssertEqual(sends.value.last?.todayRevealed, true)
        XCTAssertEqual(projections.value.last?.todayRevealed, true)
        XCTAssertEqual(evaluated.value, 1, "republishing must not re-evaluate")
    }

    // MARK: reveal-time capture

    private func rec(_ d: String, _ truth: ReadinessStatus, total: Int) -> DailyVerdictRecord {
        DailyVerdictRecord(dateISO: d, rawTotal: total, rawRecovery: total, rawTruth: truth, rawRecoveryTruth: truth)
    }

    /// (a) Rate, then the day's record is rewritten with a worse verdict: card line and label unchanged.
    func testRewriteAfterRevealLeavesCardLineAndLabelUnchanged() throws {
        let morningLog = [rec("2026-12-17", .green, total: 1), rec("2026-12-18", .green, total: 0)]
        XCTAssertTrue(SelfReportStore.setMorning(.ready, now: date("2026-12-18", hour: 7), calendar: cal))
        XCTAssertTrue(SelfReportStore.captureReveal(now: date("2026-12-18", hour: 7, minute: 2),
                                                    latestPointDayISO: "2026-12-18", log: morningLog, calendar: cal))
        let before = try XCTUnwrap(SelfReportStore.load()["2026-12-18"])
        let greenLine = "You: Ready · Dashboard: \(ReadinessStatus.green.title)"
        XCTAssertEqual(SelfReportReveal.line(report: before), greenLine)

        // 18:17: a workout rewrites the day's record to red.
        let eveningLog = [rec("2026-12-17", .green, total: 1), rec("2026-12-18", .red, total: -2)]
        XCTAssertFalse(SelfReportStore.captureReveal(now: date("2026-12-18", hour: 18, minute: 17),
                                                     latestPointDayISO: "2026-12-18", log: eveningLog, calendar: cal))
        let after = try XCTUnwrap(SelfReportStore.load()["2026-12-18"])
        XCTAssertEqual(after, before)
        XCTAssertEqual(SelfReportReveal.line(report: after), greenLine)

        let dump = SelfReportReveal.dumpLine(dateISO: "2026-12-18", report: after, log: eveningLog, calendar: cal)
        XCTAssertTrue(dump.contains("atReveal=[displayed=green raw=green total=0 at 07:02]"), dump)
        XCTAssertTrue(dump.contains("latest=[displayed=red raw=red total=-2]"), dump)
        // F-59: the label waits for the settled verdict; the reveal value alone never sets it.
        XCTAssertTrue(dump.contains("settled=pending"), dump)
        XCTAssertTrue(dump.contains("| pending |"), dump)
        XCTAssertFalse(dump.contains("harsher"), dump)
        XCTAssertFalse(dump.contains("unreliable"), dump)
    }

    /// (b) A rating made before any verdict exists captures the first verdict that appears.
    func testRatingBeforeAnyVerdictCapturesTheFirstVerdictThatAppears() throws {
        XCTAssertTrue(SelfReportStore.setMorning(.holdBack, now: date("2026-12-18", hour: 5), calendar: cal))
        XCTAssertFalse(SelfReportStore.captureReveal(now: date("2026-12-18", hour: 5), latestPointDayISO: "2026-12-18",
                                                     log: [], calendar: cal))
        // The engine dates its record by the clock, so a run on history that still ends yesterday writes a
        // "today" record from yesterday's data. That is not today's verdict: no capture.
        let log = [rec("2026-12-17", .yellow, total: -1), rec("2026-12-18", .yellow, total: -1)]
        XCTAssertFalse(SelfReportStore.captureReveal(now: date("2026-12-18", hour: 6), latestPointDayISO: "2026-12-17",
                                                     log: log, calendar: cal))
        XCTAssertNil(SelfReportStore.load()["2026-12-18"]?.revealedAt)
        XCTAssertEqual(SelfReportReveal.line(report: SelfReportStore.load()["2026-12-18"]), "You: Hold back")

        XCTAssertTrue(SelfReportStore.captureReveal(now: date("2026-12-18", hour: 6, minute: 30), latestPointDayISO: "2026-12-18",
                                                    log: log, calendar: cal))
        let r = try XCTUnwrap(SelfReportStore.load()["2026-12-18"])
        XCTAssertEqual(r.revealedDisplayed, "yellow")
        XCTAssertEqual(r.revealedRaw, "yellow")
        XCTAssertEqual(r.revealedTotal, -1)
        XCTAssertEqual(r.revealedAt, date("2026-12-18", hour: 6, minute: 30))
        XCTAssertEqual(SelfReportReveal.line(report: r), "You: Hold back · Dashboard: \(ReadinessStatus.yellow.title)")
    }

    /// (c) Stores written before the reveal fields existed still decode; the new fields round-trip.
    func testRevealFieldsAreOptionalAndRoundTrip() throws {
        let json = #"{"2026-12-01":{"morningReadiness":"ready","ratedAt":787000000}}"#
        suite?.set(Data(json.utf8), forKey: SelfReportStore.key)
        let old = try XCTUnwrap(SelfReportStore.load()["2026-12-01"])
        XCTAssertEqual(old.morning, .ready)
        XCTAssertNil(old.revealedDisplayed)
        XCTAssertNil(old.revealedRaw)
        XCTAssertNil(old.revealedTotal)
        XCTAssertNil(old.revealedAt)
        XCTAssertEqual(SelfReportReveal.line(report: old), "You: Ready")

        var r = DailySelfReport(morningReadiness: "ready")
        r.revealedDisplayed = "yellow"; r.revealedRaw = "green"; r.revealedTotal = 2
        r.revealedAt = Date(timeIntervalSinceReferenceDate: 787_000_100)
        XCTAssertEqual(try JSONDecoder().decode(DailySelfReport.self, from: JSONEncoder().encode(r)), r)
    }

    /// (d) A second capture attempt is a no-op, whatever the log says by then; no rating, no capture.
    func testSecondCaptureAttemptIsANoOp() throws {
        let log1 = [rec("2026-12-17", .green, total: 1), rec("2026-12-18", .green, total: 1)]
        XCTAssertTrue(SelfReportStore.setMorning(.ready, now: date("2026-12-18", hour: 7), calendar: cal))
        XCTAssertTrue(SelfReportStore.captureReveal(now: date("2026-12-18", hour: 7, minute: 5), latestPointDayISO: "2026-12-18",
                                                    log: log1, calendar: cal))
        let first = SelfReportStore.load()
        XCTAssertNotNil(first["2026-12-18"]?.revealedAt)
        XCTAssertFalse(SelfReportStore.captureReveal(now: date("2026-12-18", hour: 8), latestPointDayISO: "2026-12-18",
                                                     log: log1, calendar: cal))
        let log2 = [rec("2026-12-17", .green, total: 1), rec("2026-12-18", .yellow, total: -1)]
        XCTAssertFalse(SelfReportStore.captureReveal(now: date("2026-12-18", hour: 9), latestPointDayISO: "2026-12-18",
                                                     log: log2, calendar: cal))
        XCTAssertEqual(SelfReportStore.load(), first)

        // An unrated day is never captured, and no entry is created for it.
        let log3 = log1 + [rec("2026-12-19", .green, total: 1)]
        XCTAssertFalse(SelfReportStore.captureReveal(now: date("2026-12-19", hour: 7), latestPointDayISO: "2026-12-19",
                                                     log: log3, calendar: cal))
        XCTAssertNil(SelfReportStore.load()["2026-12-19"])
    }

    /// Rows with no captured values fall back to the log, labelled as unreliable.
    func testDumpWithoutCapturedValuesFallsBackToLatestMarkedUnreliable() {
        let log = [rec("2026-12-06", .yellow, total: -1), rec("2026-12-07", .green, total: 1)]
        var r = rated(.ready)
        r.ratedAt = date("2026-12-07", hour: 7)
        let line = SelfReportReveal.dumpLine(dateISO: "2026-12-07", report: r, log: log, calendar: cal)
        XCTAssertTrue(line.contains("atReveal=n/a"), line)
        XCTAssertTrue(line.contains("latest=[displayed=yellow raw=green total=1] (latest, unreliable)"), line)
        XCTAssertTrue(line.contains("| dashboard harsher |"), line)
    }

    /// Through the pipeline: rated first, then the run that brings today's verdict captures it.
    func testPipelineRunCapturesTheFirstVerdictAfterAnEarlierRating() throws {
        let savedLog = suite?.data(forKey: SharedStore.verdictLogKey)
        defer {
            if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) }
            else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        }
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        XCTAssertTrue(SelfReportStore.setMorning(.ready, now: daytimeToday, calendar: .current))

        let projections = Box<[WidgetProjection]>([]), sends = Box<[WatchPayload]>([]), evaluated = Box(0)
        let p = pipeline(now: daytimeToday, projections: projections, sends: sends, evaluated: evaluated)
        _ = p.ingest(points: try historyEndingToday(), generation: nil, source: .foreground)

        let today = SelfReportGate.dayISO(daytimeToday, calendar: .current)
        let stored = try XCTUnwrap(SharedStore.loadVerdictLog().first { $0.dateISO == today })
        let r = try XCTUnwrap(SelfReportStore.load()[today])
        XCTAssertEqual(r.revealedAt, daytimeToday)
        XCTAssertEqual(r.revealedRaw, stored.rawTruth.rawValue)
        XCTAssertEqual(r.revealedTotal, stored.rawTotal)
    }

    /// Through the pipeline: the verdict is in first, then the rating; the republish captures it.
    func testRatingAfterTheVerdictCapturesOnRepublish() throws {
        let savedLog = suite?.data(forKey: SharedStore.verdictLogKey)
        defer {
            if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) }
            else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        }
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        let projections = Box<[WidgetProjection]>([]), sends = Box<[WatchPayload]>([]), evaluated = Box(0)
        let p = pipeline(now: daytimeToday, projections: projections, sends: sends, evaluated: evaluated)
        _ = p.ingest(points: try historyEndingToday(), generation: nil, source: .foreground)
        let today = SelfReportGate.dayISO(daytimeToday, calendar: .current)
        XCTAssertNil(SelfReportStore.load()[today], "unrated: nothing captured")

        XCTAssertTrue(SelfReportStore.setMorning(.holdBack, now: daytimeToday, calendar: .current))
        p.republishSelfReport()
        let stored = try XCTUnwrap(SharedStore.loadVerdictLog().first { $0.dateISO == today })
        let r = try XCTUnwrap(SelfReportStore.load()[today])
        XCTAssertEqual(r.revealedAt, daytimeToday)
        XCTAssertEqual(r.revealedRaw, stored.rawTruth.rawValue)
        XCTAssertEqual(evaluated.value, 1, "capture must not re-evaluate")
    }

    /// The first parity fixture with its newest point relabelled as today (the engine dates its record by the clock).
    private func historyEndingToday() throws -> [DailyHealthPoint] {
        var h = ReadinessParityTests.fixtures[0].history
        let last = h.removeLast()
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(last)) as? [String: Any])
        obj["dayISO"] = SelfReportGate.dayISO(Date(), calendar: .current)
        h.append(try JSONDecoder().decode(DailyHealthPoint.self, from: JSONSerialization.data(withJSONObject: obj)))
        return h
    }

    // MARK: source scan

    func testReadinessEngineDoesNotReferenceSelfReport() throws {
        let tests = URL(fileURLWithPath: #filePath)
        let engine = tests.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HealthDashboard/Health/ReadinessEngine.swift")
        let source = try String(contentsOf: engine, encoding: .utf8)
        for name in ["SelfReport", "DailySelfReport", "MorningReadiness", "SessionRating", "SelfReportStore", "SelfReportGate"] {
            XCTAssertFalse(source.contains(name), "ReadinessEngine.swift must not reference \(name)")
        }
        for file in ["ReadinessTuning.swift"] {
            let t = try String(contentsOf: engine.deletingLastPathComponent().appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(t.contains("SelfReport"), "\(file) must not reference SelfReport")
        }
    }
}
