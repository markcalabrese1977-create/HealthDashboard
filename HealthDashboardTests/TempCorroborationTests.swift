import XCTest
@testable import HealthDashboard

#if DEBUG
// R1 — temp corroboration, on the real engine. Baseline is ReadinessParityTests' 27 neutral days
// (rhr 65, hrv 30, sleep 8 / inBed 8.7 = eff .92, rr 15, temp 36.5), then a custom today (2026-05-28).
// Temp deltas are today minus that baseline: 37.12 = +0.62, 37.3 = +0.8, 37.57 = +1.07, 36.9 = +0.4.
//
// The engine reads the verdict log (recent-sick corroborator, hysteresis gate). Every test saves the
// app-group log key, starts from a clean log, seeds only what it needs, and restores the key.
final class TempCorroborationTests: XCTestCase {

    private typealias P = ReadinessParityTests
    private static let watchFlag = "Wrist Temp ↑ (watch)"
    private static let scoredFlag = "Wrist Temp ↑"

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

    // MARK: helpers

    private func seed(_ records: [DailyVerdictRecord]) {
        suite?.set(try! JSONEncoder().encode(records), forKey: SharedStore.verdictLogKey)
    }

    private func sickRecord(_ dateISO: String, sick: Bool = true) -> DailyVerdictRecord {
        DailyVerdictRecord(dateISO: dateISO, rawTotal: -4, rawTruth: .yellow, sick: sick, rawRecoveryTruth: .yellow)
    }

    /// A green record for the previous real calendar day, so the hysteresis gate confirms a raw green.
    private func seedYesterdayGreen() {
        let y = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        var log = (try? JSONDecoder().decode([DailyVerdictRecord].self,
                                             from: suite?.data(forKey: SharedStore.verdictLogKey) ?? Data())) ?? []
        log.append(DailyVerdictRecord(dateISO: LiveEvaluationPolicy.todayISO(now: y), rawTotal: 0, rawRecovery: 0,
                                      rawTruth: .green, rawRecoveryTruth: .green))
        seed(log)
    }

    private struct Out { let result: ReadinessResult; let rec: DailyVerdictRecord }

    private func run(_ history: [DailyHealthPoint], manual: ManualReadinessInputs = .default,
                     file: StaticString = #filePath, line: UInt = #line) throws -> Out {
        let box = VerdictPersistence.Capture()
        let result = VerdictPersistence.$capture.withValue(box) {
            VerdictPersistence.withSuppressedPersistence {
                ReadinessEngine.evaluate(history: history, manual: manual)
            }
        }
        return Out(result: result, rec: try XCTUnwrap(box.record, "nothing captured", file: file, line: line))
    }

    private func run(today: DailyHealthPoint, manual: ManualReadinessInputs = .default,
                     file: StaticString = #filePath, line: UInt = #line) throws -> Out {
        try run(P.history(today: today), manual: manual, file: file, line: line)
    }

    /// 12/06 shape: RHR +2.4 (-1), sleep 6.9 (-1 under the 7.5 h need), HRV -6% (-1; S3 swapped it in for the retired efficiency score, which would have been -1), temp +0.62 (-2); one cluster (tempUp03). Efficiency stays .85 vs .92, measured not scored.
    private func dec6(temp: Double = 37.12) -> DailyHealthPoint {
        P.point(day: 28, rhr: 67.4, hrv: 28.2, sleep: 6.9, inBed: 8.1, temp: temp)
    }

    /// Baseline days 1...27 with `tweak` applied to the day numbers it names, then today.
    private func history(replacing days: [Int: DailyHealthPoint], dropping: Set<Int> = [], today: DailyHealthPoint) -> [DailyHealthPoint] {
        ((1...27).filter { !dropping.contains($0) }.map { days[$0] ?? P.point(day: $0) }) + [today]
    }

    private func assertWatch(_ o: Out, message: Bool, _ label: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(o.result.flags.contains(Self.watchFlag), "\(label): watch flag", file: file, line: line)
        XCTAssertFalse(o.result.flags.contains(Self.scoredFlag), "\(label): no scored temp flag", file: file, line: line)
        XCTAssertEqual(o.result.actionMessage.contains(TempWatchCopy.sentence), message, "\(label): message", file: file, line: line)
    }

    // MARK: 1. temp +1.07 alone

    func test1_bigUncorroboratedRiseIsGreenWithWatchAndTempZero() throws {
        let o = try run(today: P.point(day: 28, temp: 37.57))
        XCTAssertEqual(o.rec.rawTruth, .green)
        XCTAssertEqual(o.rec.signalScores?.temp, 0)
        XCTAssertTrue(o.rec.tempUp03, "tempUp03 stays the RAW flag")
        XCTAssertEqual(o.rec.tempCorroborated, false)
        XCTAssertEqual(o.result.tempCorroborated, false)
        assertWatch(o, message: true, "+1.07")
        XCTAssertEqual(MetricPresentation.wristTemp(result: o.result, today: P.point(day: 28, temp: 37.57)).tone, .neutral)
    }

    // MARK: 2 and 3. the real 12/06 shape

    func test2_dec6ShapeWithRecentSickScoresTempAndIsYellowByScore() throws {
        seed([sickRecord("2026-05-26")])
        let o = try run(today: dec6())
        XCTAssertEqual(o.rec.signalScores?.temp, -2)
        XCTAssertEqual(o.rec.rawRecovery, -5)
        XCTAssertEqual(o.rec.rawTruth, .yellow)
        let flagsOn = [o.rec.hrvConcern, o.rec.rhrUp4, o.rec.sleepShort1, o.rec.tempUp03, o.rec.rrUp10, o.rec.sleepEffLow, o.rec.sick]
            .filter { $0 }.count
        XCTAssertEqual(flagsOn, 1, "one cluster only, so yellow cannot come from forceYellow")
        XCTAssertEqual(o.rec.tempCorroborated, true)
        XCTAssertEqual(o.result.tempCorroborated, true)
        XCTAssertTrue(o.result.flags.contains(Self.scoredFlag))
        XCTAssertFalse(o.result.flags.contains(Self.watchFlag))
        XCTAssertFalse(o.result.actionMessage.contains(TempWatchCopy.sentence))
        XCTAssertEqual(MetricPresentation.wristTemp(result: o.result, today: dec6()).tone, .unfavorable)
    }

    func test3_dec6ShapeWithoutSickIsGreenWithWatchFlagAndNoMessage() throws {
        let o = try run(today: dec6())
        XCTAssertEqual(o.rec.signalScores?.temp, 0)
        XCTAssertEqual(o.rec.rawRecovery, -3)
        XCTAssertEqual(o.rec.rawTruth, .green)
        XCTAssertEqual(o.rec.tempCorroborated, false)
        assertWatch(o, message: false, "+0.62")   // 0.62 < 0.7: flag, no sentence
    }

    func testSickWindowIsThreePreviousDays() throws {
        seed([sickRecord("2026-05-25")])                      // d-3: inside
        XCTAssertEqual(try run(today: dec6()).rec.tempCorroborated, true, "sick on d-3 corroborates")
        seed([sickRecord("2026-05-24")])                      // d-4: outside
        XCTAssertEqual(try run(today: dec6()).rec.tempCorroborated, false, "sick on d-4 does not")
        seed([sickRecord("2026-05-26", sick: false)])         // logged but not sick
        XCTAssertEqual(try run(today: dec6()).rec.tempCorroborated, false, "a non-sick record does not")
    }

    func testSickExactlyThreeDaysBeforeScoresTemp() throws {
        seed([sickRecord("2026-05-25")])                      // evaluated day is 2026-05-28
        let o = try run(today: dec6())
        XCTAssertEqual(o.rec.signalScores?.temp, -2)
        XCTAssertEqual(o.rec.tempCorroborated, true)
        XCTAssertEqual(o.result.tempCorroborated, true)
        XCTAssertEqual(o.rec.rawTruth, .yellow)
        XCTAssertTrue(o.result.flags.contains(Self.scoredFlag))
        XCTAssertFalse(o.result.flags.contains(Self.watchFlag))
    }

    func testSickExactlyFourDaysBeforeDoesNotCorroborate() throws {
        seed([sickRecord("2026-05-24")])
        let o = try run(today: dec6())
        XCTAssertEqual(o.rec.signalScores?.temp, 0)
        XCTAssertEqual(o.rec.rawTruth, .green)
        XCTAssertEqual(o.rec.tempCorroborated, false)
        XCTAssertEqual(o.result.tempCorroborated, false)
        assertWatch(o, message: false, "sick d-4")
    }

    func testSickTodayCorroborates() throws {
        let o = try run(today: dec6(), manual: ManualReadinessInputs(painLevel: 0, isSick: true))
        XCTAssertEqual(o.rec.tempCorroborated, true)
        XCTAssertEqual(o.rec.signalScores?.temp, -2)
    }

    // MARK: 4, 5, 7. clusters

    func test4_threeClustersWithUncorroboratedTempAsThirdIsYellowNotRed() throws {
        let o = try run(today: P.point(day: 28, hrv: 26, sleep: 6.5, inBed: 7.1, temp: 36.9))
        XCTAssertEqual(o.rec.preR1RawTruth, .red, "the old rule counted temp as the third cluster")
        XCTAssertEqual(o.rec.rawTruth, .yellow)
        XCTAssertEqual(o.rec.rawRecoveryTruth, .yellow, "rawRecoveryTruth uses the same verdictFor with the R1 inputs")
        XCTAssertEqual(o.result.rawRecoveryTruth, .yellow)
        XCTAssertTrue(o.rec.tempUp03); XCTAssertEqual(o.rec.tempCorroborated, false)
    }

    func test5_threeClustersWithRhrAndTempStaysRed() throws {
        let o = try run(today: P.point(day: 28, rhr: 68, hrv: 26, temp: 36.9))
        XCTAssertEqual(o.rec.rawTruth, .red)
        XCTAssertEqual(o.rec.preR1RawTruth, .red)
        XCTAssertEqual(o.rec.tempCorroborated, true)
        XCTAssertTrue(o.result.flags.contains(Self.scoredFlag))
    }

    func test7_sickTodayWithTempAndAnotherFlagStaysRed() throws {
        let o = try run(today: P.point(day: 28, hrv: 26, temp: 36.9), manual: ManualReadinessInputs(painLevel: 0, isSick: true))
        XCTAssertEqual(o.rec.rawTruth, .red)
        XCTAssertEqual(o.rec.preR1RawTruth, .red)
        XCTAssertEqual(o.rec.tempCorroborated, true)
    }

    func testRecentSickPathKeepsTheOldVerdictWhenTempCounts() throws {
        seed([sickRecord("2026-05-26")])
        let o = try run(today: P.point(day: 28, hrv: 26, temp: 36.9))
        XCTAssertEqual(o.rec.tempCorroborated, true)
        XCTAssertEqual(o.rec.rawTruth, o.rec.preR1RawTruth)
        XCTAssertNotNil(o.rec.preR1RawTruth)
    }

    // MARK: 6. sustained streak, calendar-consecutive

    private func hot(_ day: Int) -> DailyHealthPoint { P.point(day: day, temp: 37.3) }

    func test6_threeConsecutiveDaysAtOrAbove07ScoresTemp() throws {
        let h = history(replacing: [26: hot(26), 27: hot(27)], today: hot(28))
        let o = try run(h)
        XCTAssertEqual(o.rec.signalScores?.temp, -3)
        XCTAssertEqual(o.rec.tempCorroborated, true)
        XCTAssertTrue(o.result.flags.contains(Self.scoredFlag))
        XCTAssertFalse(o.result.flags.contains(Self.watchFlag))
        XCTAssertEqual(o.rec.rawTruth, .green, "nothing else off: recovery -3")
    }

    func testStreakBrokenByMissingCalendarDay() throws {
        let h = history(replacing: [26: hot(26)], dropping: [27], today: hot(28))
        let o = try run(h)
        XCTAssertEqual(o.rec.signalScores?.temp, 0)
        XCTAssertEqual(o.rec.tempCorroborated, false)
    }

    func testStreakBrokenByMissingReading() throws {
        let h = history(replacing: [26: hot(26), 27: P.point(day: 27, temp: nil)], today: hot(28))
        let o = try run(h)
        XCTAssertEqual(o.rec.signalScores?.temp, 0)
        XCTAssertEqual(o.rec.tempCorroborated, false)
    }

    func testStreakBrokenByAShortRunOrALowDay() throws {
        let two = try run(history(replacing: [27: hot(27)], today: hot(28)))
        XCTAssertEqual(two.rec.tempCorroborated, false, "two days is not three")
        let low = try run(history(replacing: [26: P.point(day: 26, temp: 37.0), 27: hot(27)], today: hot(28)))
        XCTAssertEqual(low.rec.tempCorroborated, false, "+0.5 on the first day breaks it")
    }

    // MARK: 8. elevation only

    func test8_negativeDeltaScoresZeroWithNoFlagAndNoWatch() throws {
        let o = try run(today: P.point(day: 28, temp: 36.0))
        XCTAssertEqual(o.rec.signalScores?.temp, 0)
        XCTAssertFalse(o.rec.tempUp03)
        XCTAssertNil(o.rec.tempCorroborated)
        XCTAssertNil(o.result.tempCorroborated)
        XCTAssertFalse(o.result.flags.contains(Self.watchFlag))
        XCTAssertFalse(o.result.flags.contains(Self.scoredFlag))
        XCTAssertTrue(o.result.drivers.allSatisfy { $0.label != "Wrist Temp" })
        XCTAssertEqual(o.rec.preR1RawTruth, o.rec.rawTruth)
    }

    // MARK: small rises are silent

    func testSmallUncorroboratedRiseIsSilentButRecordedFalse() throws {
        let o = try run(today: P.point(day: 28, temp: 36.75))   // +0.25: old score -1, tempUp03 false
        XCTAssertEqual(o.rec.signalScores?.temp, 0)
        XCTAssertFalse(o.rec.tempUp03)
        XCTAssertEqual(o.rec.tempCorroborated, false)
        XCTAssertEqual(o.result.tempCorroborated, false)
        XCTAssertFalse(o.result.flags.contains(Self.watchFlag))
        XCTAssertFalse(o.result.flags.contains(Self.scoredFlag))
        XCTAssertFalse(o.result.actionMessage.contains(TempWatchCopy.sentence))
        XCTAssertTrue(o.result.drivers.allSatisfy { $0.label != "Wrist Temp" })
    }

    // MARK: 9 and 11. push

    func test9_uncorroboratedHalfDegreeAllowsPush() throws {
        seedYesterdayGreen()
        let o = try run(today: P.point(day: 28, temp: 37.0))
        XCTAssertEqual(o.result.truth, .green)
        XCTAssertTrue(o.result.flags.contains(Self.watchFlag))
        XCTAssertTrue(o.result.canPushKeyLift)
        XCTAssertEqual(o.result.canPushKeyLiftWithoutLoad, true)
        XCTAssertFalse(o.result.actionMessage.contains(TempWatchCopy.sentence))
    }

    func test11_uncorroboratedPoint8IsGreenWithWatchMessageAndPushBlocked() throws {
        seedYesterdayGreen()
        let o = try run(today: P.point(day: 28, temp: 37.3))
        XCTAssertEqual(o.result.truth, .green)
        XCTAssertEqual(o.rec.signalScores?.temp, 0)
        assertWatch(o, message: true, "+0.8")
        XCTAssertFalse(o.result.canPushKeyLift)
        XCTAssertEqual(o.result.canPushKeyLiftWithoutLoad, false)
    }

    func testCorroboratedTempStillBlocksPush() throws {
        seedYesterdayGreen()
        let h = history(replacing: [26: hot(26), 27: hot(27)], today: hot(28))   // sustained: corroborated
        let o = try run(h)
        XCTAssertEqual(o.result.truth, .green)
        XCTAssertEqual(o.rec.tempCorroborated, true)
        XCTAssertFalse(o.result.canPushKeyLift)
        XCTAssertEqual(o.result.canPushKeyLiftWithoutLoad, false)
    }

    // MARK: 10. preR1RawTruth

    func test10_preR1RawTruthEqualsTheOldVerdict() throws {
        XCTAssertEqual(try run(today: P.point(day: 28, temp: 37.57)).rec.preR1RawTruth, .green, "fixture 1")
        XCTAssertEqual(try run(today: dec6()).rec.preR1RawTruth, .yellow, "fixture 3: old recovery -5")
        XCTAssertEqual(try run(today: P.point(day: 28, hrv: 26, sleep: 6.5, inBed: 7.1, temp: 36.9)).rec.preR1RawTruth, .red, "fixture 4")
    }

    func testRawRecoveryTruthUsesTheR1Inputs() throws {
        let o = try run(today: dec6())
        XCTAssertEqual(o.rec.rawRecoveryTruth, .green, "applied recovery is -3")
        XCTAssertEqual(o.result.rawRecoveryTruth, .green)
        XCTAssertEqual(o.rec.preR1RawTruth, .yellow)
    }

    // MARK: decode safety

    func testRecordsAndResultsWithoutTheNewFieldsDecode() throws {
        let rec = DailyVerdictRecord(dateISO: "2026-12-06", rawTotal: -5, rawTruth: .yellow, rawRecoveryTruth: .yellow)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rec)) as! [String: Any]
        json.removeValue(forKey: "tempCorroborated"); json.removeValue(forKey: "preR1RawTruth")
        let back = try JSONDecoder().decode(DailyVerdictRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(back.tempCorroborated); XCTAssertNil(back.preR1RawTruth)

        var r = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ReadinessResult.empty)) as! [String: Any]
        r.removeValue(forKey: "tempCorroborated")
        XCTAssertNil(try JSONDecoder().decode(ReadinessResult.self, from: JSONSerialization.data(withJSONObject: r)).tempCorroborated)
    }

    func testRecordRoundTripsTheNewFields() throws {
        let rec = DailyVerdictRecord(dateISO: "2026-12-06", rawTotal: -5, rawTruth: .yellow, rawRecoveryTruth: .yellow,
                                     tempCorroborated: false, preR1RawTruth: .red)
        let back = try JSONDecoder().decode(DailyVerdictRecord.self, from: JSONEncoder().encode(rec))
        XCTAssertEqual(back.tempCorroborated, false); XCTAssertEqual(back.preR1RawTruth, .red)
    }
}
#endif
