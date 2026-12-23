import XCTest
@testable import HealthDashboard

#if DEBUG
// Engine-level fixtures for each rule of the verdict logic that R1Replay mirrors. Each runs the real
// engine, asserts its rawTruth, asserts the mirrored verdict equals it, and asserts which rule decided it
// (so a fixture cannot pass for the wrong reason). New tests; ReadinessParityGolden.swift is untouched.
//
// Baseline is ReadinessParityTests' 27 neutral days (rhr 65, hrv 30, sleep 8 / inBed 8.7, rr 15,
// temp 36.5). Triggers used: hrvDown10 = hrv 26; rhrUp3 = rhr 68; tempUp03 = temp 36.9;
// rrUp10 = rr 17.2 (2-day avg); sleepEffLow = sleep 8 with inBed 9.9 (logged, not counted since S3); sleepShort1 = sleep <= 6.5 (R3: need 7.5 - 1.0).
final class VerdictMirrorFixtureTests: XCTestCase {

    private typealias P = ReadinessParityTests

    private func run(_ today: DailyHealthPoint, manual: ManualReadinessInputs = .default,
                     file: StaticString = #filePath, line: UInt = #line) throws
        -> (rec: DailyVerdictRecord, inp: R1Replay.Inputs, truth: ReadinessStatus) {
        let box = VerdictPersistence.Capture()
        _ = VerdictPersistence.$capture.withValue(box) {
            VerdictPersistence.withSuppressedPersistence {
                ReadinessEngine.evaluate(history: P.history(today: today), manual: manual)
            }
        }
        let rec = try XCTUnwrap(box.record, "nothing captured", file: file, line: line)
        let inp = try XCTUnwrap(R1Replay.inputs(from: rec, pain: manual.painLevel), file: file, line: line)
        return (rec, inp, rec.rawTruth)
    }

    private func total(_ i: R1Replay.Inputs) -> Int { i.recovery }   // F-54: the verdict's score is recovery alone

    // 1. Exactly 3 clusters, total above the red cutoff: red by forceRed (clusters) only.
    func testThreeClustersAboveRedCutoffIsRedByForceRedOnly() throws {
        let r = try run(P.point(day: 28, rhr: 68, hrv: 26, temp: 36.9))
        XCTAssertEqual(R1Replay.clusterCount(r.inp), 3)
        XCTAssertGreaterThan(total(r.inp), ReadinessTuning.redTotalCutoff)      // score path cannot make it red
        XCTAssertFalse(r.inp.sick); XCTAssertLessThan(r.inp.pain, ReadinessTuning.painForceRedMinLevel)
        XCTAssertEqual(r.truth, .red)
        XCTAssertEqual(R1Replay.verdict(r.inp), r.truth)
    }

    // 2. Exactly 2 clusters, total above the yellow cutoff: yellow by clusters only.
    func testTwoClustersAboveYellowCutoffIsYellowByClustersOnly() throws {
        let r = try run(P.point(day: 28, rhr: 68, temp: 36.9))
        XCTAssertEqual(R1Replay.clusterCount(r.inp), 2)
        XCTAssertGreaterThan(total(r.inp), ReadinessTuning.yellowTotalCutoff)   // score path cannot make it yellow
        XCTAssertEqual(r.truth, .yellow)
        XCTAssertEqual(R1Replay.verdict(r.inp), r.truth)
    }

    // 3. Sick plus one corroborating flag, total above the red cutoff: red by the sick clause only.
    func testSickPlusCorroboratingFlagIsRedBySickClauseOnly() throws {
        let r = try run(P.point(day: 28, rhr: 68), manual: ManualReadinessInputs(painLevel: 0, isSick: true))
        XCTAssertTrue(r.inp.sick); XCTAssertTrue(r.inp.rhrUp3)
        XCTAssertEqual(R1Replay.clusterCount(r.inp), 2)                         // below forceRed's 3
        XCTAssertGreaterThan(total(r.inp), ReadinessTuning.redTotalCutoff)
        XCTAssertEqual(r.truth, .red)
        XCTAssertEqual(R1Replay.verdict(r.inp), r.truth)
    }

    // 3b. Sick plus tempUp03 alone (sick today corroborates temp): red by the sick clause's temp term only.
    func testSickPlusTempIsRedBySickClauseTempTermOnly() throws {
        let r = try run(P.point(day: 28, temp: 36.9), manual: ManualReadinessInputs(painLevel: 0, isSick: true))
        XCTAssertTrue(r.inp.sick); XCTAssertTrue(r.inp.tempUp03)
        XCTAssertFalse(r.inp.rhrUp3 || r.inp.hrvDown10 || r.inp.sleepShort1 || r.inp.rrUp10)
        XCTAssertEqual(R1Replay.clusterCount(r.inp), 2)
        XCTAssertGreaterThan(total(r.inp), ReadinessTuning.redTotalCutoff)
        XCTAssertEqual(r.truth, .red)
        XCTAssertEqual(R1Replay.verdict(r.inp), r.truth)
    }

    // 4. Pain >= 5 with recovery <= -4, total above the red cutoff: red by the pain clause only.
    func testPainAndLowRecoveryIsRedByPainClauseOnly() throws {
        let manual = ManualReadinessInputs(painLevel: ReadinessTuning.painForceRedMinLevel, isSick: false)
        let r = try run(P.point(day: 28, sleep: 5.9), manual: manual)
        XCTAssertLessThanOrEqual(r.inp.recovery, ReadinessTuning.painForceRedRecoveryMax)
        XCTAssertGreaterThan(total(r.inp), ReadinessTuning.redTotalCutoff)
        XCTAssertLessThan(R1Replay.clusterCount(r.inp), ReadinessTuning.forceRedClusters)
        XCTAssertFalse(r.inp.sick)
        XCTAssertEqual(r.truth, .red)
        XCTAssertEqual(R1Replay.verdict(r.inp), r.truth)
    }

    // 5a. S3: sleepEffLow is logged but not counted: rhr + temp are two clusters, so yellow, not red.
    func testSleepEffLowIsNotTheThirdCluster() throws {
        let r = try run(P.point(day: 28, rhr: 68, inBed: 9.9, temp: 36.9))
        XCTAssertTrue(r.inp.sleepEffLow)
        XCTAssertEqual(R1Replay.clusterCount(r.inp), 2)
        XCTAssertGreaterThan(total(r.inp), ReadinessTuning.redTotalCutoff)
        XCTAssertEqual(r.truth, .yellow)
        XCTAssertEqual(R1Replay.verdict(r.inp), r.truth)
    }

    // 5b. S3: sleepEffLow is not the second cluster: rhr alone is one cluster, so green, not yellow.
    func testSleepEffLowIsNotTheSecondCluster() throws {
        let r = try run(P.point(day: 28, rhr: 68, inBed: 9.9))
        XCTAssertTrue(r.inp.sleepEffLow)
        XCTAssertEqual(R1Replay.clusterCount(r.inp), 1)
        XCTAssertGreaterThan(total(r.inp), ReadinessTuning.yellowTotalCutoff)
        XCTAssertEqual(r.truth, .green)
        XCTAssertEqual(R1Replay.verdict(r.inp), r.truth)
    }

    // 6a. Corroborated temp (rrUp10) as the third cluster: engine red, temp-zeroed counterfactual yellow.
    func testThreeClustersWithCorroboratedTempIsRedAndZeroingTempIsYellow() throws {
        let r = try run(P.point(day: 28, hrv: 26, rr: 17.2, temp: 36.9))
        XCTAssertTrue(r.inp.tempUp03)                                           // counted: corroborated by rrUp10
        XCTAssertEqual(r.rec.tempCorroborated, true)
        XCTAssertEqual(R1Replay.clusterCount(r.inp), 3)
        XCTAssertEqual(r.truth, .red)
        XCTAssertEqual(R1Replay.verdict(r.inp), r.truth)

        let sc = try XCTUnwrap(r.rec.signalScores)
        let zeroed = R1Replay.zeroingTemp(r.inp, tempScore: sc.temp, convergenceBonus: sc.convergenceBonus)
        XCTAssertEqual(R1Replay.clusterCount(zeroed), 2)
        XCTAssertEqual(R1Replay.verdict(zeroed), .yellow)
    }

    // 6b. Uncorroborated temp as the would-be third cluster: the engine no longer counts it, so it is
    // yellow (two clusters), and the mirror, fed the record, agrees. The raw flag stays logged.
    func testThreeClustersWithUncorroboratedTempIsYellow() throws {
        let r = try run(P.point(day: 28, hrv: 26, sleep: 6.5, inBed: 7.1, temp: 36.9))
        XCTAssertTrue(r.rec.tempUp03)                                           // raw flag logged
        XCTAssertEqual(r.rec.tempCorroborated, false)
        XCTAssertFalse(r.inp.tempUp03)                                          // mirror input counts only corroborated temp
        XCTAssertEqual(R1Replay.clusterCount(r.inp), 2)
        XCTAssertEqual(r.rec.preR1RawTruth, .red)                               // the old rule counted it
        XCTAssertEqual(r.truth, .yellow)
        XCTAssertEqual(R1Replay.verdict(r.inp), r.truth)
    }
}
#endif
