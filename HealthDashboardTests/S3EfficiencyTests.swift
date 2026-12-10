import XCTest
@testable import HealthDashboard

#if DEBUG
// S3 commit B — the sleep-efficiency SCORE is retired, the measurement kept. Efficiency has no relation to
// HRV (rho -0.01), resting HR (-0.05) or wrist temp (-0.03) over 325 nights. Baseline is
// ReadinessParityTests' 27 neutral days (sleep 8 / inBed 8.7, eff .92); today's inBed sets the drop:
// inBed 9.3 = eff .860 (drop .06), inBed 9.9 = eff .808 (drop .112, sleepEffLow).
final class S3EfficiencyTests: XCTestCase {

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

    private func seedYesterdayGreen() {
        let y = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        let rec = DailyVerdictRecord(dateISO: LiveEvaluationPolicy.todayISO(now: y), rawTotal: 0, rawRecovery: 0,
                                     rawTruth: .green, rawRecoveryTruth: .green)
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

    func testDropOfSixPointsLeavesRecoveryUnchanged() throws {
        let base = try run(P.point(day: 28))
        let o = try run(P.point(day: 28, inBed: 9.3))
        XCTAssertEqual(o.rec.rawRecovery, base.rec.rawRecovery, "an efficiency drop of 0.06 must not move recovery")
        XCTAssertEqual(o.rec.rawRecovery, 0)
        XCTAssertEqual(o.rec.signalScores?.sleepEff, -1, "signalScores.sleepEff keeps the score the OLD rule gave")
        XCTAssertEqual(o.rec.signalScores?.effScored, false)
        XCTAssertFalse(o.r.flags.contains("Sleep quality ↓"))
        XCTAssertNil(o.r.drivers.first { $0.label == "Sleep Efficiency" })
    }

    func testDropOfTwelvePointsIsNoLongerTheSecondClusterAndDoesNotForceYellow() throws {
        // rhr 68 is one cluster (rhrUp3, score -1). Efficiency drop .112 used to be the second cluster -> forceYellow.
        let o = try run(P.point(day: 28, rhr: 68, inBed: 9.9))
        XCTAssertTrue(o.rec.sleepEffLow, "the raw flag is still logged")
        XCTAssertEqual(o.rec.rawRecovery, -1, "only the rhr score counts")
        XCTAssertEqual(o.rec.rawTruth, .green, "one cluster and total -1: green, not yellow")
        XCTAssertEqual(o.rec.signalScores?.sleepEff, -1)
        XCTAssertEqual(o.rec.signalScores?.effScored, false)
    }

    func testDropOfTwelvePointsAsThirdClusterDoesNotForceRed() throws {
        let o = try run(P.point(day: 28, rhr: 68, inBed: 9.9, temp: 36.9))
        XCTAssertTrue(o.rec.sleepEffLow)
        XCTAssertNotEqual(o.rec.rawTruth, .red, "rhr + corroborated-less temp + eff used to be 3 clusters")
        XCTAssertEqual(o.rec.rawTruth, .yellow, "rhr + temp are the two counted clusters at most")
    }

    func testPushIsNotBlockedByEfficiencyAlone() throws {
        seedYesterdayGreen()
        let control = try run(P.point(day: 28))
        XCTAssertEqual(control.r.truth, .green)
        XCTAssertTrue(control.r.canPushKeyLift, "control: a neutral day allows push")
        let o = try run(P.point(day: 28, inBed: 9.9))
        XCTAssertTrue(o.rec.sleepEffLow)
        XCTAssertEqual(o.r.truth, .green)
        XCTAssertTrue(o.r.canPushKeyLift, "efficiency alone must not block push")
        XCTAssertEqual(o.r.canPushKeyLiftWithoutLoad, true)
    }

    func testMeasurementIsKeptAndTileToneIsNeutral() throws {
        let o = try run(P.point(day: 28, inBed: 9.9))
        XCTAssertEqual(try XCTUnwrap(o.r.effCur), 8 / 9.9, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(o.r.effBase), 8 / 8.7, accuracy: 1e-9)
        XCTAssertLessThan(try XCTUnwrap(o.r.effDelta), -0.10)
        let d = MetricPresentation.sleepEfficiency(result: o.r)
        XCTAssertEqual(d.valueText, "81%")
        XCTAssertEqual(d.tone, .neutral)
    }

    func testEffScoredIsOptionalAndDecodeSafe() throws {
        let old = #"{"hrv":0,"rhr":0,"sleep":0,"sleepEff":-1,"temp":0,"spo2":0,"rr":0,"pain":0,"sick":0,"convergenceBonus":0,"loadMod":0}"#
        let s = try JSONDecoder().decode(SignalScores.self, from: Data(old.utf8))
        XCTAssertNil(s.effScored, "a record written before S3 has no effScored: its sleepEff was scored")
        var n = s; n.effScored = false
        let back = try JSONDecoder().decode(SignalScores.self, from: try JSONEncoder().encode(n))
        XCTAssertEqual(back.effScored, false)
    }
}
#endif
