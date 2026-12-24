import XCTest
@testable import HealthDashboard

#if DEBUG
// F-58 and F-55: pins for lines the mutation tables showed unguarded. They pin CURRENT behaviour, so they
// cannot go red on the unchanged code; their aim is shown by the mutation of each pinned line (see the plan).
final class FollowUpPinTests: XCTestCase {

    private typealias P = ReadinessParityTests
    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedLog: Data?
    private var savedStore: Data?

    override func setUp() {
        super.setUp()
        savedLog = suite?.data(forKey: SharedStore.verdictLogKey)
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        savedStore = suite?.data(forKey: SelfReportStore.key)
        suite?.removeObject(forKey: SelfReportStore.key)
    }
    override func tearDown() {
        if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) } else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        if let savedStore { suite?.set(savedStore, forKey: SelfReportStore.key) } else { suite?.removeObject(forKey: SelfReportStore.key) }
        super.tearDown()
    }

    private func capture(_ history: [DailyHealthPoint]) throws -> DailyVerdictRecord {
        let box = VerdictPersistence.Capture()
        _ = VerdictPersistence.$capture.withValue(box) {
            VerdictPersistence.withSuppressedPersistence { ReadinessEngine.evaluate(history: history, manual: .default) }
        }
        return try XCTUnwrap(box.record)
    }

    // MARK: F-58 (ReadinessEngine.swift:484, the oldRuleTruth illness floor)

    /// Sick logged yesterday, recovery 0, load -2: the old rule's total (-2) is green on its own, so the floor
    /// is what makes oldRuleTruth yellow. Without the floor on that line it would be green.
    func testOldRuleTruthAppliesTheIllnessFloorOnALoadDay() throws {
        let sick = DailyVerdictRecord(dateISO: "2026-05-27", rawTotal: -4, rawTruth: .yellow, sick: true, rawRecoveryTruth: .yellow)
        suite?.set(try JSONEncoder().encode([sick]), forKey: SharedStore.verdictLogKey)
        let rec = try capture(P.history(today: P.point(day: 28, trimp: 50), baselineTrimp: 30))   // ratio 1.67 -> -2
        XCTAssertEqual(rec.signalScores?.loadMod, -2)
        XCTAssertEqual(rec.oldRuleTotal, -2)
        XCTAssertGreaterThan(try XCTUnwrap(rec.oldRuleTotal), ReadinessTuning.yellowTotalCutoff)   // score alone: green
        XCTAssertEqual(rec.illnessFloor, true)
        XCTAssertEqual(rec.oldRuleTruth, .yellow)
    }

    // MARK: F-58 (R1Replay.swift:122, push under load)

    func testR1ReplayPushIsAllowedUnderLoad() {
        var i = R1Replay.Inputs(recovery: 2, loadMod: -3, hrvConcern: false, hrvDown10: false, rhrUp3: false,
                                sleepShort1: false, tempUp03: false, rrUp10: false, sleepEffLow: false, sick: false, pain: 0)
        XCTAssertEqual(R1Replay.verdict(i), .green)
        XCTAssertTrue(R1Replay.pushAllowed(i, verdict: .green, ignoringTemp: false), "load -3 must not block push (F-54)")
        i.loadMod = -6
        XCTAssertTrue(R1Replay.pushAllowed(i, verdict: .green, ignoringTemp: false), "load -6 must not block push (F-54)")
    }

    // MARK: F-55 (SelfReport.swift:194, the morning-entry condition in captureReveal)

    /// A report can exist before the rating (F-59's settle creates one). captureReveal must not capture into it.
    func testCaptureRevealNeedsAMorningEntry() throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let at = cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 11))!
        let log = [DailyVerdictRecord(dateISO: "2026-12-23", rawTotal: -3, rawRecovery: -3, rawTruth: .yellow, rawRecoveryTruth: .yellow)]
        XCTAssertTrue(SelfReportStore.captureSettle(now: at, incomingDateISO: "2026-12-23", logBefore: log, calendar: cal))
        XCTAssertNotNil(SelfReportStore.load()["2026-12-23"])
        XCTAssertNil(SelfReportStore.load()["2026-12-23"]?.morningReadiness)
        XCTAssertFalse(SelfReportStore.captureReveal(now: at, latestPointDayISO: "2026-12-23", log: log, calendar: cal))
        XCTAssertNil(SelfReportStore.load()["2026-12-23"]?.revealedAt)
        // Once rated, the same call captures.
        XCTAssertTrue(SelfReportStore.setMorning(.holdBack, now: at, calendar: cal))
        XCTAssertTrue(SelfReportStore.captureReveal(now: at, latestPointDayISO: "2026-12-23", log: log, calendar: cal))
    }
}
#endif
