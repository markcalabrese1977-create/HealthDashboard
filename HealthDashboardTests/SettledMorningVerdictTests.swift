import XCTest
@testable import HealthDashboard

// F-59: the settled morning verdict (the day's last verdict record written before 11:00 local, stored once by
// the first stored write at or after 11:00), the match label that uses it, the card line that names a change
// since rating, and the dump. Days are the 12/22 and 12/23 device shapes; times are UTC through `cal`.
@MainActor
final class SettledMorningVerdictTests: XCTestCase {

    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func date(_ iso: String, hour: Int, minute: Int = 0, second: Int = 0) -> Date {
        let p = iso.split(separator: "-").compactMap { Int($0) }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: hour, minute: minute, second: second))!
    }

    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedStore: Data?
    private var savedLog: Data?
    private var savedHook: ((DailyVerdictRecord, [DailyVerdictRecord], Date) -> Void)?

    override func setUp() {
        super.setUp()
        savedStore = suite?.data(forKey: SelfReportStore.key)
        suite?.removeObject(forKey: SelfReportStore.key)
        savedLog = suite?.data(forKey: SharedStore.verdictLogKey)
        savedHook = VerdictLogWriteHook.beforeUpsert
    }
    override func tearDown() {
        if let savedStore { suite?.set(savedStore, forKey: SelfReportStore.key) } else { suite?.removeObject(forKey: SelfReportStore.key) }
        if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) } else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        VerdictLogWriteHook.beforeUpsert = savedHook
        super.tearDown()
    }

    private func rec(_ d: String, _ truth: ReadinessStatus, total: Int, sick: Bool = false) -> DailyVerdictRecord {
        DailyVerdictRecord(dateISO: d, rawTotal: total, rawRecovery: total, rawTruth: truth, sick: sick, rawRecoveryTruth: truth)
    }

    /// Rates and captures at reveal exactly as the device did.
    private func rateAndReveal(_ day: String, _ m: MorningReadiness, at: Date, log: [DailyVerdictRecord]) {
        XCTAssertTrue(SelfReportStore.setMorning(m, now: at, calendar: cal))
        XCTAssertTrue(SelfReportStore.captureReveal(now: at, latestPointDayISO: day, log: log, calendar: cal))
    }

    // 12/22: rated Take it easy at 06:00 on yellow -4; rewritten red -11 at 06:00:43.
    private let log1222Morning: [DailyVerdictRecord] = [
        DailyVerdictRecord(dateISO: "2026-12-21", rawTotal: -5, rawRecovery: -5, rawTruth: .yellow, sick: true, rawRecoveryTruth: .yellow),
        DailyVerdictRecord(dateISO: "2026-12-22", rawTotal: -4, rawRecovery: -4, rawTruth: .yellow, rawRecoveryTruth: .yellow),
    ]
    private var log1222Settled: [DailyVerdictRecord] { [log1222Morning[0], rec("2026-12-22", .red, total: -11)] }

    // 12/23: rated Hold back at 06:33 on red -7; rewritten yellow -3 at 07:01.
    private var log1223Morning: [DailyVerdictRecord] { [rec("2026-12-22", .red, total: -11), rec("2026-12-23", .red, total: -7)] }
    private var log1223Settled: [DailyVerdictRecord] { [rec("2026-12-22", .red, total: -11), rec("2026-12-23", .yellow, total: -3)] }

    // MARK: label follows settled

    func testLabelFollowsSettledWhenRevealAndSettledDiffer_1222() throws {
        rateAndReveal("2026-12-22", .takeItEasy, at: date("2026-12-22", hour: 6, second: 36), log: log1222Morning)
        XCTAssertTrue(SelfReportStore.captureSettle(now: date("2026-12-22", hour: 11, minute: 5), incomingDateISO: "2026-12-22",
                                                    logBefore: log1222Settled, calendar: cal))
        let r = try XCTUnwrap(SelfReportStore.load()["2026-12-22"])
        XCTAssertEqual(r.revealedDisplayed, "yellow")
        XCTAssertEqual(r.settledDisplayed, "red")
        XCTAssertEqual(r.settledRaw, "red")
        XCTAssertEqual(r.settledTotal, -11)
        let line = SelfReportReveal.dumpLine(dateISO: "2026-12-22", report: r, log: log1222Settled, calendar: cal)
        XCTAssertTrue(line.contains("atReveal=[displayed=yellow raw=yellow total=-4 at 06:00]"), line)
        XCTAssertTrue(line.contains("settled=[displayed=red raw=red total=-11 at 11:05]"), line)
        XCTAssertTrue(line.contains("latest=[displayed=red raw=red total=-11]"), line)
        XCTAssertTrue(line.contains("| match |"), line)            // Take it easy vs settled red
        XCTAssertFalse(line.contains("softer"), line)              // what the reveal value would have said
    }

    func testLabelFollowsSettledWhenRevealAndSettledDiffer_1223() throws {
        rateAndReveal("2026-12-23", .holdBack, at: date("2026-12-23", hour: 6, minute: 33), log: log1223Morning)
        XCTAssertTrue(SelfReportStore.captureSettle(now: date("2026-12-23", hour: 11), incomingDateISO: "2026-12-23",
                                                    logBefore: log1223Settled, calendar: cal))
        let r = try XCTUnwrap(SelfReportStore.load()["2026-12-23"])
        let line = SelfReportReveal.dumpLine(dateISO: "2026-12-23", report: r, log: log1223Settled, calendar: cal)
        XCTAssertTrue(line.contains("atReveal=[displayed=red raw=red total=-7 at 06:33]"), line)
        XCTAssertTrue(line.contains("settled=[displayed=yellow raw=yellow total=-3 at 11:00]"), line)
        XCTAssertTrue(line.contains("| match |"), line)            // Hold back vs settled yellow
        XCTAssertFalse(line.contains("harsher"), line)
    }

    // MARK: pending, write-once, none before the cutoff

    func testLabelIsPendingBeforeTheCutoff() throws {
        rateAndReveal("2026-12-23", .holdBack, at: date("2026-12-23", hour: 6, minute: 33), log: log1223Morning)
        XCTAssertFalse(SelfReportStore.captureSettle(now: date("2026-12-23", hour: 10, minute: 59), incomingDateISO: "2026-12-23",
                                                     logBefore: log1223Settled, calendar: cal))
        let r = try XCTUnwrap(SelfReportStore.load()["2026-12-23"])
        XCTAssertNil(r.settledAt)
        let line = SelfReportReveal.dumpLine(dateISO: "2026-12-23", report: r, log: log1223Settled, calendar: cal)
        XCTAssertTrue(line.contains("settled=pending"), line)
        XCTAssertTrue(line.contains("| pending |"), line)
        XCTAssertFalse(line.contains("unreliable"), line)
    }

    func testCutoffIsANamedElevenOClockConstant() {
        XCTAssertEqual(SelfReportSettleRule.cutoffHour, 11)
    }

    func testSettleIsWriteOnce() throws {
        rateAndReveal("2026-12-23", .holdBack, at: date("2026-12-23", hour: 6, minute: 33), log: log1223Morning)
        XCTAssertTrue(SelfReportStore.captureSettle(now: date("2026-12-23", hour: 11), incomingDateISO: "2026-12-23",
                                                    logBefore: log1223Settled, calendar: cal))
        let first = try XCTUnwrap(SelfReportStore.load()["2026-12-23"])
        // 14:00: the day's record is now green; the settled value must not move.
        XCTAssertFalse(SelfReportStore.captureSettle(now: date("2026-12-23", hour: 14), incomingDateISO: "2026-12-23",
                                                     logBefore: [rec("2026-12-22", .red, total: -11), rec("2026-12-23", .green, total: 1)],
                                                     calendar: cal))
        XCTAssertEqual(SelfReportStore.load()["2026-12-23"], first)
    }

    func testNoRecordBeforeTheCutoffSettlesAsNone() throws {
        XCTAssertTrue(SelfReportStore.setMorning(.ready, now: date("2026-12-23", hour: 9), calendar: cal))
        XCTAssertTrue(SelfReportStore.captureSettle(now: date("2026-12-23", hour: 11, minute: 30), incomingDateISO: "2026-12-23",
                                                    logBefore: [rec("2026-12-22", .red, total: -11)], calendar: cal))
        let r = try XCTUnwrap(SelfReportStore.load()["2026-12-23"])
        XCTAssertNotNil(r.settledAt)
        XCTAssertNil(r.settledDisplayed)
        let line = SelfReportReveal.dumpLine(dateISO: "2026-12-23", report: r, log: [rec("2026-12-22", .red, total: -11)], calendar: cal)
        XCTAssertTrue(line.contains("settled=none before 11:00"), line)
        XCTAssertTrue(line.contains("| no settle |"), line)
    }

    func testSettleOnAnUnratedDayIsKeptWhenTheRatingComesLater() throws {
        XCTAssertTrue(SelfReportStore.captureSettle(now: date("2026-12-23", hour: 11), incomingDateISO: "2026-12-23",
                                                    logBefore: log1223Settled, calendar: cal))
        XCTAssertNil(SelfReportStore.load()["2026-12-23"]?.morningReadiness)
        XCTAssertTrue(SelfReportStore.setMorning(.holdBack, now: date("2026-12-23", hour: 12), calendar: cal))
        let r = try XCTUnwrap(SelfReportStore.load()["2026-12-23"])
        XCTAssertEqual(r.morningReadiness, "holdBack")
        XCTAssertEqual(r.settledDisplayed, "yellow")
    }

    func testAWriteForAnotherDayDoesNotSettle() {
        XCTAssertFalse(SelfReportStore.captureSettle(now: date("2026-12-23", hour: 11), incomingDateISO: "2026-12-22",
                                                     logBefore: log1223Settled, calendar: cal))
        XCTAssertNil(SelfReportStore.load()["2026-12-23"]?.settledAt)
    }

    /// The app's verdict-log write hands the hook the log as it stood before the upsert.
    func testVerdictLogWriteCallsTheHookWithTheLogBeforeTheUpsert() throws {
        let today = LiveEvaluationPolicy.todayISO(now: Date())
        let before = DailyVerdictRecord(dateISO: today, rawTotal: -7, rawRecovery: -7, rawTruth: .red, rawRecoveryTruth: .red)
        suite?.set(try JSONEncoder().encode([before]), forKey: SharedStore.verdictLogKey)
        var seen: (DailyVerdictRecord, [DailyVerdictRecord])?
        VerdictLogWriteHook.beforeUpsert = { incoming, logBefore, _ in seen = (incoming, logBefore) }
        let after = DailyVerdictRecord(dateISO: today, rawTotal: -3, rawRecovery: -3, rawTruth: .yellow, rawRecoveryTruth: .yellow)
        SharedStore.appendVerdictLog(after)
        let s = try XCTUnwrap(seen, "appendVerdictLog did not call the hook")
        XCTAssertEqual(s.0, after)
        XCTAssertEqual(s.1, [before])
    }

    // MARK: decode

    /// Passes in the red state too: the fields are additive optionals in the scaffold.
    func testOldStoresDecodeWithTheSettledFieldsNil() throws {
        let json = #"{"2026-12-20":{"morningReadiness":"ready","ratedAt":788000000,"revealedDisplayed":"green","revealedRaw":"green","revealedTotal":3,"revealedAt":788000000}}"#
        let r = try XCTUnwrap(try JSONDecoder().decode([String: DailySelfReport].self, from: Data(json.utf8))["2026-12-20"])
        XCTAssertEqual(r.revealedDisplayed, "green")
        XCTAssertNil(r.settledDisplayed); XCTAssertNil(r.settledRaw); XCTAssertNil(r.settledTotal); XCTAssertNil(r.settledAt)
    }

    // MARK: card line

    private func report(_ m: MorningReadiness, revealed: ReadinessStatus, settled: ReadinessStatus? = nil) -> DailySelfReport {
        var r = DailySelfReport(morningReadiness: m.rawValue, ratedAt: date("2026-12-23", hour: 6, minute: 33))
        r.revealedDisplayed = revealed.rawValue; r.revealedRaw = revealed.rawValue; r.revealedTotal = -7
        r.revealedAt = date("2026-12-23", hour: 6, minute: 33)
        if let settled {
            r.settledDisplayed = settled.rawValue; r.settledRaw = settled.rawValue; r.settledTotal = -3
            r.settledAt = date("2026-12-23", hour: 11)
        }
        return r
    }

    func testCardLineSameVerdictIsUnchanged() {
        XCTAssertEqual(SelfReportReveal.line(report: report(.holdBack, revealed: .red), current: .red),
                       "You: Hold back · Dashboard: Red")
        XCTAssertEqual(SelfReportReveal.line(report: report(.holdBack, revealed: .red, settled: .red), current: .yellow),
                       "You: Hold back · Dashboard: Red")
    }

    func testCardLineBeforeSettleNamesTheCurrentVerdict() {
        XCTAssertEqual(SelfReportReveal.line(report: report(.holdBack, revealed: .red), current: .yellow),
                       "You: Hold back · Dashboard when you rated: Red, now Yellow")
    }

    func testCardLineAfterSettleNamesTheSettledVerdict() {
        XCTAssertEqual(SelfReportReveal.line(report: report(.holdBack, revealed: .red, settled: .yellow), current: .green),
                       "You: Hold back · Dashboard when you rated: Red, settled: Yellow")
    }

    // MARK: dump: manual input before settle

    private func write(_ day: String, hour: Int, minute: Int = 0, pain: Int, sick: Bool) -> VerdictWriteEntry {
        VerdictWriteEntry(date: date(day, hour: hour, minute: minute), dateISO: day, rawTruth: "yellow", rawRecoveryTruth: "yellow",
                          flags: [], recovery: -4, total: -4, pain: pain, sick: sick)
    }

    func testDumpMarksManualInputChangedBeforeTheCutoff() {
        let r = report(.takeItEasy, revealed: .yellow, settled: .red)
        let changed = [write("2026-12-22", hour: 5, minute: 42, pain: 0, sick: false),
                       write("2026-12-22", hour: 8, pain: 0, sick: true)]
        XCTAssertTrue(SelfReportReveal.dumpLine(dateISO: "2026-12-22", report: r, log: log1222Settled, calendar: cal, writes: changed)
                        .contains("manual input before settle"))
        let painChanged = [write("2026-12-22", hour: 5, pain: 0, sick: false), write("2026-12-22", hour: 10, minute: 59, pain: 3, sick: false)]
        XCTAssertTrue(SelfReportReveal.dumpLine(dateISO: "2026-12-22", report: r, log: log1222Settled, calendar: cal, writes: painChanged)
                        .contains("manual input before settle"))
    }

    func testDumpDoesNotMarkUnchangedOrAfterCutoffOrOtherDayInput() {
        let r = report(.takeItEasy, revealed: .yellow, settled: .red)
        let writes = [write("2026-12-21", hour: 19, pain: 0, sick: true),       // previous day
                      write("2026-12-22", hour: 5, pain: 0, sick: false),
                      write("2026-12-22", hour: 6, pain: 0, sick: false),
                      write("2026-12-22", hour: 11, pain: 4, sick: false)]      // at the cutoff: after settle
        XCTAssertFalse(SelfReportReveal.dumpLine(dateISO: "2026-12-22", report: r, log: log1222Settled, calendar: cal, writes: writes)
                        .contains("manual input before settle"))
    }
}

#if DEBUG
// preR1RawTruth applies the illness floor; F-60 floor card state. Baseline is ReadinessParityTests' neutral
// days; today is 2026-05-28 (as S3IllnessFloorTests).
final class PreR1FloorAndFloorCardTests: XCTestCase {

    private typealias P = ReadinessParityTests
    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedLog: Data?

    override func setUp() {
        super.setUp()
        savedLog = suite?.data(forKey: SharedStore.verdictLogKey)
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
    }
    override func tearDown() {
        if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) } else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        super.tearDown()
    }

    private func seedSick(_ dateISO: String) {
        let rec = DailyVerdictRecord(dateISO: dateISO, rawTotal: -4, rawTruth: .yellow, sick: true, rawRecoveryTruth: .yellow)
        suite?.set(try! JSONEncoder().encode([rec]), forKey: SharedStore.verdictLogKey)
    }

    private func run(_ today: DailyHealthPoint, manual: ManualReadinessInputs = .default) throws -> (r: ReadinessResult, rec: DailyVerdictRecord) {
        let box = VerdictPersistence.Capture()
        let r = VerdictPersistence.$capture.withValue(box) {
            VerdictPersistence.withSuppressedPersistence {
                ReadinessEngine.evaluate(history: P.history(today: today), manual: manual)
            }
        }
        return (r, try XCTUnwrap(box.record))
    }

    /// 12/23 shape: recovery green on its own, sick logged the day before, no temp flag.
    private func flooredDay() throws -> (r: ReadinessResult, rec: DailyVerdictRecord) {
        seedSick("2026-05-27")
        return try run(P.point(day: 28))
    }

    func testPreR1EqualsTheLiveVerdictOnAFloorDayWithNoTempFlag() throws {
        let o = try flooredDay()
        XCTAssertFalse(o.rec.tempUp03)
        XCTAssertEqual(o.rec.illnessFloor, true)
        XCTAssertEqual(o.rec.rawTruth, .yellow)
        XCTAssertEqual(o.rec.preR1RawTruth, .yellow)
        XCTAssertEqual(o.rec.preR1RawTruth, o.rec.rawTruth)
        XCTAssertEqual(o.rec.preR1Floored, true)
    }

    func testPreR1FloorNoteNamesTheFirstFlooredDay() {
        func r(_ d: String, _ floored: Bool?) -> DailyVerdictRecord {
            DailyVerdictRecord(dateISO: d, rawTotal: 0, rawTruth: .green, rawRecoveryTruth: .green, preR1Floored: floored)
        }
        XCTAssertEqual(SharedStore.preR1FloorNote(log: [r("2026-12-22", nil), r("2026-12-25", true), r("2026-12-24", true)]),
                       "Note: preR1RawTruth applies the illness floor from 2026-12-24; earlier days do not.")
        XCTAssertEqual(SharedStore.preR1FloorNote(log: [r("2026-12-22", nil)]),
                       "Note: no day logged with the floored preR1RawTruth yet; every preR1RawTruth so far is unfloored.")
    }

    func testFloorCardStateOnAFlooredGreenScoreDay() throws {
        let o = try flooredDay()
        XCTAssertEqual(o.r.illnessFloor, true)
        XCTAssertEqual(o.r.resolveMessageState(manual: .default), .yellowIllnessFloor)
        let p = o.r.presentation(manual: .default)
        XCTAssertTrue(p.explanation.hasPrefix(IllnessFloorCardCopy.explanation), p.explanation)
        XCTAssertEqual(IllnessFloorCardCopy.explanation,
                       "Held at yellow: you logged sick in the last few days. Today's signals on their own read green.")
        XCTAssertFalse(p.explanation.contains("Multiple recovery signals"))
    }

    func testFloorCardStateIsNotReachedOnAGenuineClusterYellow() throws {
        let f = try XCTUnwrap(P.fixtures.first { $0.name == "yellow_cluster" })
        let r = VerdictPersistence.withSuppressedPersistence { ReadinessEngine.evaluate(history: f.history, manual: f.manual) }
        XCTAssertEqual(r.action, .yellow)
        XCTAssertNotEqual(r.illnessFloor, true)
        XCTAssertEqual(r.resolveMessageState(manual: f.manual), .yellowCluster)
    }

    /// Guard (passes in the red state): the floor state leaves the driver rows' tone as it was.
    func testFloorStateLeavesDriverRowsAsTheyWere() throws {
        let o = try flooredDay()
        var unfloored = o.r; unfloored.illnessFloor = nil
        XCTAssertEqual(o.r.driverDisplays(manual: .default).map(\.sentiment),
                       unfloored.driverDisplays(manual: .default).map(\.sentiment))
    }
}
#endif
