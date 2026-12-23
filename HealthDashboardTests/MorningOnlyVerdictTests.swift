import XCTest
@testable import HealthDashboard

#if DEBUG   // VerdictPersistence.capture is DEBUG-only

/// F-54 (owner decision 2026-12-20): the load term leaves the verdict. loadMod is still computed and logged,
/// the record keeps what the old rule would have given (oldRuleTotal / oldRuleTruth, loadScored = false),
/// and the card says today's activity in words without changing the colour.
final class MorningOnlyVerdictTests: XCTestCase {

    private typealias P = ReadinessParityTests

    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedLog: Data?

    override func setUp() {
        super.setUp()
        savedLog = suite?.data(forKey: SharedStore.verdictLogKey)
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
    }

    override func tearDown() {
        if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) }
        else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        super.tearDown()
    }

    // MARK: Helpers

    /// Runs the real engine with persistence suppressed; returns the record it would have logged and the result.
    private func capture(_ history: [DailyHealthPoint], manual: ManualReadinessInputs = .default,
                         file: StaticString = #filePath, line: UInt = #line) throws -> (rec: DailyVerdictRecord, result: ReadinessResult) {
        let box = VerdictPersistence.Capture()
        let result = VerdictPersistence.$capture.withValue(box) {
            VerdictPersistence.withSuppressedPersistence {
                ReadinessEngine.evaluate(history: history, manual: manual)
            }
        }
        let rec = try XCTUnwrap(box.record, "nothing captured", file: file, line: line)
        return (rec, result)
    }

    private func isoDay(offset: Int) -> String {
        let d = Calendar.current.date(byAdding: .day, value: offset, to: Date()) ?? Date()
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// The parity fixture `yellow_load_only`: recovery 0, load -4 (TRIMP 90 vs 50, three activity highs).
    private var loadOnlyHistory: [DailyHealthPoint] {
        P.history(today: P.point(day: 28, steps: 14000, activeEnergy: 900, exercise: 90, trimp: 90), baselineTrimp: 50)
    }

    /// The parity fixture `red_load_recovery_green`: recovery -2 (pain 5), load -5.
    private var redLoadHistory: [DailyHealthPoint] {
        P.history(today: P.point(day: 28, steps: 14000, activeEnergy: 900, exercise: 90, trimp: 130), baselineTrimp: 50)
    }

    /// raw verdicts of every parity fixture under the OLD rule (the golden before F-54).
    private let oldRuleRawTruth: [String: ReadinessStatus] = [
        "green_neutral": .green, "green_missing_signals": .green, "yellow_cluster": .yellow,
        "yellow_isolated_rr": .green, "yellow_load_only": .yellow, "red_recovery_cluster": .red,
        "red_load_recovery_green": .red, "out_of_range_hrv_rhr": .green, "red_sick": .yellow, "red_high_pain": .green,
    ]

    // MARK: 1. A load-only yellow day is green

    func testLoadOnlyYellowDayIsGreenAndKeepsTheOldRuleValues() throws {
        let (rec, r) = try capture(loadOnlyHistory)
        XCTAssertEqual(rec.signalScores?.loadMod, -4)
        XCTAssertEqual(rec.rawRecovery, 0)
        XCTAssertEqual(rec.rawTruth, .green)
        XCTAssertEqual(rec.rawTotal, 0)
        XCTAssertEqual(r.totalScore, 0)
        XCTAssertEqual(r.action, .green)
        XCTAssertEqual(r.loadMod, -4)
        XCTAssertEqual(rec.oldRuleTotal, -4)
        XCTAssertEqual(rec.oldRuleTruth, .yellow)
        XCTAssertEqual(rec.preR1RawTruth, .green, "preR1 is the live rules without the temp rule: no load either")

        let pain5 = ManualReadinessInputs(painLevel: 5, isSick: false)
        let (rec2, r2) = try capture(redLoadHistory, manual: pain5)
        XCTAssertEqual(rec2.rawRecovery, -2)
        XCTAssertEqual(rec2.signalScores?.loadMod, -5)
        XCTAssertEqual(rec2.rawTruth, .green)
        XCTAssertEqual(rec2.rawTotal, -2)
        XCTAssertEqual(r2.action, .green)
        XCTAssertEqual(rec2.oldRuleTotal, -7)
        XCTAssertEqual(rec2.oldRuleTruth, .red)
    }

    // MARK: 2. A recovery yellow is unchanged

    func testRecoveryYellowIsUnchangedWithLoadOnTop() throws {
        let (rec, _) = try capture(P.history(today: P.point(day: 28, rhr: 70, hrv: 25, trimp: 90), baselineTrimp: 50))
        let load = try XCTUnwrap(rec.signalScores?.loadMod)
        let recovery = try XCTUnwrap(rec.rawRecovery)
        XCTAssertLessThan(load, 0)
        XCTAssertEqual(rec.rawTruth, .yellow)
        XCTAssertEqual(rec.rawRecoveryTruth, .yellow)
        XCTAssertEqual(rec.rawTotal, recovery)
        XCTAssertEqual(rec.oldRuleTotal, recovery + load)
        XCTAssertEqual(rec.oldRuleTruth, .yellow)
    }

    // MARK: 3. Push is no longer blocked by load alone

    /// Recovery +3 (HRV 37 vs 30, RHR 62 vs 65, 9 h sleep), as in CanPushWithoutLoadTests.
    private func recoveryPlus3(trimp: Double?, baselineTrimp: Double?, steps: Double = 8000) -> [DailyHealthPoint] {
        P.history(today: P.point(day: 28, rhr: 62, hrv: 37, sleep: 9.0, inBed: 9.7, steps: steps, trimp: trimp),
                  baselineTrimp: baselineTrimp)
    }

    private func seedGreenYesterday() {
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        SharedStore.appendVerdictLog(DailyVerdictRecord(dateISO: isoDay(offset: -1), rawTotal: 4, rawRecovery: 4,
                                                        rawTruth: .green, rawRecoveryTruth: .green))
    }

    func testPushIsNoLongerBlockedByLoadAlone() throws {
        seedGreenYesterday()
        let r = ReadinessEngine.evaluate(history: recoveryPlus3(trimp: 70, baselineTrimp: 30), manual: .default)   // ratio 2.33 -> -3
        XCTAssertEqual(r.loadMod, -3)
        XCTAssertEqual(r.truth, .green)
        XCTAssertTrue(r.canPushKeyLift, "load alone no longer blocks push")
        XCTAssertEqual(r.canPushKeyLiftWithoutLoad, true)

        // Over a grid of loads, push equals push-without-load.
        for (trimp, steps) in [(30.0, 8000.0), (40, 8000), (50, 8000), (70, 8000), (70, 12000)] {
            seedGreenYesterday()
            let g = ReadinessEngine.evaluate(history: recoveryPlus3(trimp: trimp, baselineTrimp: 30, steps: steps), manual: .default)
            XCTAssertEqual(g.canPushKeyLift, g.canPushKeyLiftWithoutLoad, "trimp \(trimp) steps \(steps) load \(String(describing: g.loadMod))")
            XCTAssertTrue(g.canPushKeyLift, "trimp \(trimp) steps \(steps)")
        }
    }

    // MARK: 4. Old-rule fields are logged

    func testOldRuleFieldsAreLoggedForEveryParityFixture() throws {
        for f in P.fixtures {
            let (rec, _) = try capture(f.history, manual: f.manual)
            let s = try XCTUnwrap(rec.signalScores, f.name)
            let recovery = try XCTUnwrap(rec.rawRecovery, f.name)
            XCTAssertEqual(s.loadScored, false, f.name)
            XCTAssertEqual(rec.rawTotal, recovery, f.name)
            XCTAssertEqual(rec.oldRuleTotal, recovery + s.loadMod, f.name)
            XCTAssertEqual(rec.oldRuleTruth, oldRuleRawTruth[f.name], f.name)
            XCTAssertEqual(rec.rawTruth, rec.rawRecoveryTruth, "\(f.name): the verdict is the recovery-only verdict")
        }
        // The replay mirror agrees with the engine on a heavy-load day.
        let pain5 = ManualReadinessInputs(painLevel: 5, isSick: false)
        let (rec, _) = try capture(redLoadHistory, manual: pain5)
        let inputs = try XCTUnwrap(R1Replay.inputs(from: rec, pain: 5))
        XCTAssertEqual(R1Replay.verdict(inputs), rec.rawTruth)
    }

    // MARK: 5. Old records still decode (passes before the change: the fields are additive optionals)

    func testRecordsWrittenBeforeTheChangeDecodeWithTheNewFieldsNil() throws {
        let json = #"""
        {"dateISO":"2026-12-12","rawTotal":-6,"rawRecovery":-2,"rawTruth":"yellow","rawRecoveryTruth":"green",
         "signalScores":{"hrv":-1,"rhr":0,"sleep":0,"sleepEff":0,"temp":0,"spo2":0,"rr":0,"pain":0,"sick":0,
                         "convergenceBonus":0,"loadMod":-4,"effScored":false}}
        """#
        let rec = try JSONDecoder().decode(DailyVerdictRecord.self, from: Data(json.utf8))
        XCTAssertNil(rec.oldRuleTotal)
        XCTAssertNil(rec.oldRuleTruth)
        XCTAssertNil(rec.signalScores?.loadScored)
        XCTAssertEqual(rec.rawTotal, -6)

        let entryJSON = #"{"date":787000000,"dateISO":"2026-12-12","rawTruth":"yellow","rawRecoveryTruth":"green","flags":[],"recovery":-2,"total":-6,"pain":0,"sick":false}"#
        XCTAssertNil(try JSONDecoder().decode(VerdictWriteEntry.self, from: Data(entryJSON.utf8)).loadMod)

        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ReadinessResult.empty)) as! [String: Any]
        legacy.removeValue(forKey: "loadMod")
        XCTAssertNil(try JSONDecoder().decode(ReadinessResult.self, from: JSONSerialization.data(withJSONObject: legacy)).loadMod)
    }

    // MARK: 6. The morning after a pre-change load-yellow record is not held
    // (guards current behaviour: the load-origin branch already exists, so this cannot go red first)

    func testMorningAfterAPreChangeLoadYellowRecordIsNotHeld() throws {
        let yesterday = DailyVerdictRecord(dateISO: isoDay(offset: -1), rawTotal: -6, rawRecovery: -2,
                                           rawTruth: .yellow, rawRecoveryTruth: .green)
        SharedStore.appendVerdictLog(yesterday)
        let r = ReadinessEngine.evaluate(history: P.history(today: P.point(day: 28)), manual: .default)
        XCTAssertEqual(r.rawTruth, .green)
        XCTAssertEqual(r.truth, .green, "load-origin yellow yesterday: nothing to confirm")
        XCTAssertEqual(DisplayedTruth.resolve(raw: .green, previous: yesterday), .green)
    }

    // MARK: 7. Card activity line

    func testActivityLineWordingAndThresholds() {
        XCTAssertEqual(ActivityLoadLine.aboveUsualLoadMod, -1)
        XCTAssertEqual(ActivityLoadLine.wellAboveUsualLoadMod, -2)
        XCTAssertEqual(ActivityLoadLine.farAboveUsualLoadMod, -4)
        let tail = " This doesn't change today's colour."
        XCTAssertNil(ActivityLoadLine.text(loadMod: nil))
        XCTAssertNil(ActivityLoadLine.text(loadMod: 0))
        XCTAssertEqual(ActivityLoadLine.text(loadMod: -1), "Activity so far today: above your usual." + tail)
        XCTAssertEqual(ActivityLoadLine.text(loadMod: -2), "Activity so far today: well above your usual." + tail)
        XCTAssertEqual(ActivityLoadLine.text(loadMod: -3), "Activity so far today: well above your usual." + tail)
        XCTAssertEqual(ActivityLoadLine.text(loadMod: -4), "Activity so far today: far above your usual." + tail)
        XCTAssertEqual(ActivityLoadLine.text(loadMod: -5), "Activity so far today: far above your usual." + tail)
    }

    func testActivityLineIsOnTheCardAndNeverChangesTheColourOrCopy() throws {
        seedGreenYesterday()
        var base = ReadinessEngine.evaluate(history: recoveryPlus3(trimp: nil, baselineTrimp: nil), manual: .default)
        base.loadMod = 0
        let p0 = base.presentation(manual: .default)
        XCTAssertNil(p0.trainingLine)
        for m in [-1, -2, -3, -4, -5] {
            var r = base
            r.loadMod = m
            let p = r.presentation(manual: .default)
            XCTAssertEqual(p.trainingLine, ActivityLoadLine.text(loadMod: m))
            XCTAssertNotNil(p.trainingLine, "loadMod \(m)")
            XCTAssertEqual(p.headline, p0.headline)
            XCTAssertEqual(p.subline, p0.subline)
            XCTAssertEqual(p.explanation, p0.explanation)
            XCTAssertEqual(r.truth, base.truth)
        }
    }

    // MARK: Dumps

    func testVerdictLogLineShowsTheOldRuleBesideTheLiveValues() {
        let rec = DailyVerdictRecord(dateISO: "2026-12-21", rawTotal: 0, rawRecovery: 0, rawTruth: .green,
                                     rawRecoveryTruth: .green, oldRuleTotal: -4, oldRuleTruth: .yellow)
        let line = SharedStore.verdictLogLine(rec)
        XCTAssertTrue(line.contains("| green | total=0 |"), line)
        XCTAssertTrue(line.contains("oldRule=yellow/-4"), line)
        let old = DailyVerdictRecord(dateISO: "2026-12-12", rawTotal: -6, rawRecovery: -2, rawTruth: .yellow, rawRecoveryTruth: .green)
        XCTAssertFalse(SharedStore.verdictLogLine(old).contains("oldRule="))
    }

    func testWriteHistoryCarriesTheLoadTerm() {
        let scores = SignalScores(hrv: 0, rhr: 0, sleep: 0, sleepEff: 0, temp: 0, spo2: 0, rr: 0, pain: 0, sick: 0,
                                  convergenceBonus: 0, loadMod: -4, effScored: false, loadScored: false)
        let rec = DailyVerdictRecord(dateISO: "2026-12-21", rawTotal: 0, rawRecovery: 0, rawTruth: .green,
                                     rawRecoveryTruth: .green, signalScores: scores, oldRuleTotal: -4, oldRuleTruth: .yellow)
        let e = VerdictWriteHistory.entry(for: rec, pain: 0, at: Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertEqual(e.loadMod, -4)
        XCTAssertTrue(VerdictWriteHistory.line(e).contains("load=-4"), VerdictWriteHistory.line(e))
        var other = e
        other.loadMod = -2
        XCTAssertFalse(VerdictWriteHistory.sameContent(e, other), "a load change is a new write")
    }

    func testLoadScoringNoteNamesTheFirstUnscoredDay() {
        let scored = SignalScores(hrv: 0, rhr: 0, sleep: 0, sleepEff: 0, temp: 0, spo2: 0, rr: 0, pain: 0, sick: 0,
                                  convergenceBonus: 0, loadMod: -1, effScored: false)
        var unscored = scored
        unscored.loadScored = false
        let before = DailyVerdictRecord(dateISO: "2026-12-20", rawTotal: -1, rawRecovery: 0, rawTruth: .green,
                                        rawRecoveryTruth: .green, signalScores: scored)
        let after1 = DailyVerdictRecord(dateISO: "2026-12-21", rawTotal: 0, rawRecovery: 0, rawTruth: .green,
                                        rawRecoveryTruth: .green, signalScores: unscored)
        let after2 = DailyVerdictRecord(dateISO: "2026-12-22", rawTotal: 0, rawRecovery: 0, rawTruth: .green,
                                        rawRecoveryTruth: .green, signalScores: unscored)
        XCTAssertEqual(SharedStore.loadScoringNote(field: "rawTotal", log: [before, after2, after1]),
                       "Note: rawTotal excludes the load term from 2026-12-21 (F-54); earlier days include it.")
        XCTAssertEqual(SharedStore.loadScoringNote(field: "revealedTotal", log: [before]),
                       "Note: every revealedTotal so far includes the load term (no day logged under F-54 yet).")
    }
}
#endif
