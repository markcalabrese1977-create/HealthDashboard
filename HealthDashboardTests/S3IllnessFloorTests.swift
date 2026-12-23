import XCTest
@testable import HealthDashboard

#if DEBUG
// S3 D — illness carryover floor. A sick record in the verdict log on any of the previous
// tempSickCorroborationDays (3) days, with today not sick, floors the RAW verdict at yellow (green -> yellow
// only), through the shared verdictFor so rawTruth, rawRecoveryTruth and (from 2026-12-23) preR1RawTruth agree.
// Retiring the efficiency score would have turned 2026-12-06 green, a day the owner labelled yellow.
// Baseline is ReadinessParityTests' 27 neutral days; today is 2026-05-28.
final class S3IllnessFloorTests: XCTestCase {

    private typealias P = ReadinessParityTests
    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedLog: Data?
    private var savedLoad: Any?
    private var loadKey = ""
    private let loadSuite = "group.com.markcalabrese.eliteperformance"

    override func setUp() {
        super.setUp()
        savedLog = suite?.data(forKey: SharedStore.verdictLogKey)
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        loadKey = "mechanicalLoad." + f.string(from: Date())
        savedLoad = UserDefaults(suiteName: loadSuite)?.object(forKey: loadKey)
        UserDefaults(suiteName: loadSuite)?.removeObject(forKey: loadKey)
    }
    override func tearDown() {
        if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) }
        else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        let l = UserDefaults(suiteName: loadSuite)
        if let savedLoad { l?.set(savedLoad, forKey: loadKey) } else { l?.removeObject(forKey: loadKey) }
        super.tearDown()
    }

    private func seedSick(_ dateISO: String) {
        let rec = DailyVerdictRecord(dateISO: dateISO, rawTotal: -4, rawTruth: .yellow, sick: true, rawRecoveryTruth: .yellow)
        suite?.set(try! JSONEncoder().encode([rec]), forKey: SharedStore.verdictLogKey)
    }

    private func run(_ today: DailyHealthPoint, manual: ManualReadinessInputs = .default,
                     file: StaticString = #filePath, line: UInt = #line) throws -> (r: ReadinessResult, rec: DailyVerdictRecord) {
        let box = VerdictPersistence.Capture()
        let r = VerdictPersistence.$capture.withValue(box) {
            VerdictPersistence.withSuppressedPersistence {
                ReadinessEngine.evaluate(history: P.history(today: today), manual: manual)
            }
        }
        return (r, try XCTUnwrap(box.record, file: file, line: line))
    }

    /// 12/06 under the S3 rules: RHR +2.4 (-1), sleep 8 h (0), temp +0.62 corroborated by the sick log (-2); recovery -3.
    private func dec6() -> DailyHealthPoint { P.point(day: 28, rhr: 67.4, sleep: 8, inBed: 8.7, temp: 37.12) }

    func test1_dec6ShapeWithSickTwoDaysEarlierIsYellowWithFloor() throws {
        seedSick("2026-05-26")
        let o = try run(dec6())
        XCTAssertEqual(o.rec.rawRecovery, -3)
        XCTAssertEqual(o.rec.signalScores?.temp, -2)
        XCTAssertEqual(o.rec.rawTruth, .yellow)
        XCTAssertEqual(o.rec.rawRecoveryTruth, .yellow, "rawRecoveryTruth agrees with rawTruth")
        XCTAssertEqual(o.rec.illnessFloor, true)
        XCTAssertEqual(o.r.action, .yellow)
        XCTAssertTrue(o.r.actionMessage.contains(IllnessFloorCopy.sentence))
        XCTAssertFalse(o.r.canPushKeyLift)
    }

    func test2_dec5ShapeWithSickOneDayEarlierIsYellow() throws {
        seedSick("2026-05-27")
        let o = try run(P.point(day: 28))      // recovery 0, no flags
        XCTAssertEqual(o.rec.rawRecovery, 0)
        XCTAssertEqual(o.rec.rawTruth, .yellow)
        XCTAssertEqual(o.rec.illnessFloor, true)
    }

    func test3_sickFourDaysEarlierDoesNotFloor() throws {
        seedSick("2026-05-24")
        let o = try run(dec6())
        XCTAssertEqual(o.rec.rawTruth, .green)
        XCTAssertNotEqual(o.rec.illnessFloor, true)
        XCTAssertFalse(o.r.actionMessage.contains(IllnessFloorCopy.sentence))
        seedSick("2026-05-25")                 // d-3 is inside the window
        XCTAssertEqual(try run(P.point(day: 28)).rec.illnessFloor, true)
    }

    func test4_aDayAlreadyRedStaysRedAndFloorIsFalse() throws {
        seedSick("2026-05-26")
        let o = try run(P.point(day: 28, rhr: 68, hrv: 26, temp: 36.9))     // three clusters: red
        XCTAssertEqual(o.rec.rawTruth, .red)
        XCTAssertEqual(o.rec.illnessFloor, false)
        XCTAssertFalse(o.r.actionMessage.contains(IllnessFloorCopy.sentence))
    }

    func test4b_aDayAlreadyYellowIsUnchangedAndFloorIsFalse() throws {
        seedSick("2026-05-26")
        let o = try run(P.point(day: 28, rhr: 68, temp: 36.9))             // two clusters: yellow
        XCTAssertEqual(o.rec.rawTruth, .yellow)
        XCTAssertEqual(o.rec.illnessFloor, false)
    }

    /// From 2026-12-23 preR1RawTruth applies the floor too (before, it was green here, unfloored).
    func test5_preR1RawTruthIsFlooredFrom20261223() throws {
        seedSick("2026-05-26")
        let o = try run(dec6())
        XCTAssertEqual(o.rec.rawTruth, .yellow)
        XCTAssertEqual(o.rec.preR1RawTruth, .yellow, "the pre-R1 counterfactual uses the same verdictFor with the floor")
        XCTAssertEqual(o.rec.preR1Floored, true)
    }

    func test6_sickTodayDoesNotUseTheFloor() throws {
        seedSick("2026-05-26")
        let o = try run(P.point(day: 28), manual: ManualReadinessInputs(painLevel: 0, isSick: true))
        XCTAssertNil(o.rec.illnessFloor, "sick today: the carryover is not evaluated (a sick day is already yellow or red)")
    }

    func test7_dumpLineShowsFloorOnlyWhenTrue() {
        let on = DailyVerdictRecord(dateISO: "2026-12-06", rawTotal: -3, rawRecovery: -3, rawTruth: .yellow,
                                    rawRecoveryTruth: .yellow, illnessFloor: true)
        XCTAssertTrue(SharedStore.verdictLogLine(on).hasSuffix(" | floor"))
        let off = DailyVerdictRecord(dateISO: "2026-12-06", rawTotal: -3, rawRecovery: -3, rawTruth: .yellow,
                                     rawRecoveryTruth: .yellow, illnessFloor: false)
        XCTAssertFalse(SharedStore.verdictLogLine(off).contains("floor"))
    }

    func test8_illnessFloorIsDecodeSafe() throws {
        let old = #"{"dateISO":"2026-05-01","rawTotal":0,"rawTruth":"green","rawRecoveryTruth":"green"}"#
        XCTAssertNil(try JSONDecoder().decode(DailyVerdictRecord.self, from: Data(old.utf8)).illnessFloor)
        let rec = DailyVerdictRecord(dateISO: "2026-05-01", rawTotal: 0, rawTruth: .yellow, rawRecoveryTruth: .yellow, illnessFloor: true)
        XCTAssertEqual(try JSONDecoder().decode(DailyVerdictRecord.self, from: JSONEncoder().encode(rec)).illnessFloor, true)
    }
}
#endif
