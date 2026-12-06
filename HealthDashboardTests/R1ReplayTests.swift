import XCTest
@testable import HealthDashboard

#if DEBUG
final class R1ReplayTests: XCTestCase {

    // MARK: fixtures

    private func scores(hrv: Int = 0, rhr: Int = 0, sleep: Int = 0, temp: Int = 0, rr: Int = 0,
                        conv: Int = 0, load: Int = 0) -> SignalScores {
        SignalScores(hrv: hrv, rhr: rhr, sleep: sleep, sleepEff: 0, temp: temp, spo2: 0, rr: rr,
                     pain: 0, sick: 0, convergenceBonus: conv, loadMod: load)
    }

    /// A record whose rawTruth is whatever the engine rules say for these inputs.
    private func record(_ date: String, recovery: Int, scores s: SignalScores,
                        tempUp03: Bool = false, rhrUp3: Bool = false, rrUp10: Bool = false,
                        sick: Bool = false) -> DailyVerdictRecord {
        var i = R1Replay.Inputs(recovery: recovery, loadMod: s.loadMod, hrvConcern: false, hrvDown10: false,
                                rhrUp3: rhrUp3, sleepShort1: false, tempUp03: tempUp03, rrUp10: rrUp10,
                                sleepEffLow: false, sick: sick, pain: 0)
        i.recovery = recovery
        return DailyVerdictRecord(dateISO: date, rawTotal: recovery + s.loadMod, rawRecovery: recovery,
                                  rawTruth: R1Replay.verdict(i), rhrUp4: rhrUp3, tempUp03: tempUp03, rrUp10: rrUp10,
                                  sick: sick, rawRecoveryTruth: .green, signalScores: s)
    }

    private func day(_ date: String, tempDelta: Double? = nil, replayed: DailyVerdictRecord,
                     logged: DailyVerdictRecord? = nil, baselineDays: Int = 20) -> R1Replay.Day {
        R1Replay.Day(dateISO: date, baselineDays: baselineDays, tempDelta: tempDelta, rhrDelta: nil,
                     rrDelta: nil, replayed: replayed, logged: logged)
    }

    // MARK: pure pieces

    func testTempScoreFromDeltaUsesEngineBands() {
        XCTAssertEqual(R1Replay.tempScore(fromDelta: nil), 0)
        XCTAssertEqual(R1Replay.tempScore(fromDelta: 0.1), 0)
        XCTAssertEqual(R1Replay.tempScore(fromDelta: 0.3), -1)
        XCTAssertEqual(R1Replay.tempScore(fromDelta: 0.5), -2)
        XCTAssertEqual(R1Replay.tempScore(fromDelta: 0.8), -3)
        XCTAssertEqual(R1Replay.tempScore(fromDelta: -0.5), 0)   // elevation only
    }

    func testSickWithinIsInclusiveOfTheDayAndThreeDaysBack() {
        let sick: Set<String> = ["2026-12-01"]
        XCTAssertTrue(R1Replay.sickWithin("2026-12-01", sickDates: sick))
        XCTAssertTrue(R1Replay.sickWithin("2026-12-04", sickDates: sick))
        XCTAssertFalse(R1Replay.sickWithin("2026-12-05", sickDates: sick))
        XCTAssertFalse(R1Replay.sickWithin("2026-11-30", sickDates: sick))
    }

    func testVerdictMirrorsEngineRulesOnHandCases() {
        func i(_ recovery: Int, tempUp03: Bool = false, rhrUp3: Bool = false, rrUp10: Bool = false) -> R1Replay.Inputs {
            R1Replay.Inputs(recovery: recovery, loadMod: 0, hrvConcern: false, hrvDown10: false, rhrUp3: rhrUp3,
                            sleepShort1: false, tempUp03: tempUp03, rrUp10: rrUp10, sleepEffLow: false,
                            sick: false, pain: 0)
        }
        XCTAssertEqual(R1Replay.verdict(i(-3)), .green)
        XCTAssertEqual(R1Replay.verdict(i(-4)), .yellow)
        XCTAssertEqual(R1Replay.verdict(i(-7)), .red)
        XCTAssertEqual(R1Replay.verdict(i(0, tempUp03: true, rhrUp3: true)), .yellow)             // 2 clusters
        XCTAssertEqual(R1Replay.verdict(i(0, tempUp03: true, rhrUp3: true, rrUp10: true)), .red)  // 3 clusters
    }

    // MARK: self-check against the real engine

    func testDiagnosticVerdictReproducesEngineRawTruthOnEveryParityFixture() throws {
        for f in ReadinessParityTests.fixtures {
            let box = VerdictPersistence.Capture()
            _ = VerdictPersistence.$capture.withValue(box) {
                VerdictPersistence.withSuppressedPersistence {
                    ReadinessEngine.evaluate(history: f.history, manual: f.manual)
                }
            }
            let rec = try XCTUnwrap(box.record, "\(f.name): nothing captured")
            let inp = try XCTUnwrap(R1Replay.inputs(from: rec, pain: f.manual.painLevel), f.name)
            XCTAssertEqual(R1Replay.verdict(inp), rec.rawTruth, "\(f.name): diagnostic verdict != engine rawTruth")
        }
    }

    func testCaptureStoresNothing() {
        let key = SharedStore.verdictLogKey
        let suite = UserDefaults(suiteName: SharedStore.appGroupID)
        let before = suite?.data(forKey: key)
        let f = ReadinessParityTests.fixtures[0]
        let box = VerdictPersistence.Capture()
        _ = VerdictPersistence.$capture.withValue(box) {
            VerdictPersistence.withSuppressedPersistence {
                ReadinessEngine.evaluate(history: f.history, manual: f.manual)
            }
        }
        XCTAssertNotNil(box.record)
        XCTAssertEqual(suite?.data(forKey: key), before)
    }

    // MARK: variants

    func testVariantAZeroesUncorroboratedTempBAndCKeepItWhenSickRecent() throws {
        // d1 sick (logged). d2: hrv -1, sleep -1, temp -3 → total -5 yellow; temp delta 0.8 but streak 1.
        let d1 = day("2026-12-01", replayed: record("2026-12-01", recovery: -4, scores: scores(),
                                                    sick: true),
                     logged: record("2026-12-01", recovery: -4, scores: scores(), sick: true))
        let r2 = record("2026-12-02", recovery: -5, scores: scores(hrv: -1, sleep: -1, temp: -3), tempUp03: true)
        let rows = R1Replay.rows(from: [d1, day("2026-12-02", tempDelta: 0.8, replayed: r2)])
        let row = try XCTUnwrap(rows.last)
        XCTAssertEqual(row.replayedTruth, .yellow)
        XCTAssertEqual(row.tempScoreFromDelta, -3)
        XCTAssertEqual(row.tempStreak, 1)
        XCTAssertTrue(row.sickWithin)

        let a = try XCTUnwrap(row.a)
        XCTAssertEqual(a.recovery, -2)
        XCTAssertEqual(a.verdict, .green)
        XCTAssertTrue(a.tempZeroed); XCTAssertTrue(a.changed)

        let b = try XCTUnwrap(row.b)           // sick within 3 days → temp counts → unchanged
        XCTAssertEqual(b.verdict, .yellow)
        XCTAssertFalse(b.tempZeroed); XCTAssertFalse(b.changed)
    }

    func testVariantAZeroingRecomputesConvergenceBonusAndForceRules() throws {
        // temp -1 + rhrUp3 + rrUp10 flags... use tempUp03 only corroborated by nothing: 3 clusters
        // (tempUp03, sleepShort1-like via hrvConcern) → zeroing temp drops below 3, bonus goes away.
        var s = scores(hrv: -1, temp: -1, conv: -1)
        s.sleepEff = 0
        var rec = record("2026-12-02", recovery: -3, scores: s, tempUp03: true)
        rec = DailyVerdictRecord(dateISO: rec.dateISO, rawTotal: -3, rawRecovery: -3, rawTruth: .red,
                                 hrvConcern: true, sleepShort1: true, tempUp03: true, rawRecoveryTruth: .red,
                                 signalScores: s)
        let row = try XCTUnwrap(R1Replay.rows(from: [day("2026-12-02", tempDelta: 0.4, replayed: rec)]).first)
        XCTAssertEqual(row.replayedTruth, .red)                     // 3 clusters → forceRed
        let a = try XCTUnwrap(row.a)
        XCTAssertEqual(a.recovery, -3 - (-1) - (-1) + 0)            // temp and the bonus both removed → -1
        XCTAssertEqual(a.verdict, .yellow)                          // 2 clusters → forceYellow
    }

    func testVariantCFloorsGreenAtYellowWithinSickWindowOnly() throws {
        let sickDay = record("2026-12-01", recovery: -4, scores: scores(), sick: true)
        let d1 = day("2026-12-01", replayed: sickDay, logged: sickDay)
        func green(_ d: String) -> R1Replay.Day { day(d, replayed: record(d, recovery: 0, scores: scores())) }
        let rows = R1Replay.rows(from: [d1, green("2026-12-02"), green("2026-12-04"), green("2026-12-05")])
        XCTAssertEqual(rows[1].c?.verdict, .yellow)    // d+1
        XCTAssertEqual(rows[1].a?.verdict, .green)
        XCTAssertEqual(rows[2].c?.verdict, .yellow)    // d+3, last day inside the window
        XCTAssertEqual(rows[3].c?.verdict, .green)     // d+4, outside
        XCTAssertTrue(rows[1].c?.changed ?? false)
    }

    func testStreakCountsConsecutiveDaysAtOrAboveMagnitude() throws {
        func d(_ n: Int, _ t: Double?) -> R1Replay.Day {
            day(String(format: "2026-12-%02d", n), tempDelta: t,
                replayed: record(String(format: "2026-12-%02d", n), recovery: 0, scores: scores()))
        }
        let rows = R1Replay.rows(from: [d(1, 0.8), d(2, 0.9), d(3, 0.6), d(4, 0.7), d(5, 0.75), d(6, 0.7)])
        XCTAssertEqual(rows.map(\.tempStreak), [1, 2, 0, 1, 2, 3])
    }

    func testPushOptionsDifferWhenDeltaAtMagnitude() throws {
        let r = record("2026-12-02", recovery: -5, scores: scores(hrv: -1, sleep: -1, temp: -3), tempUp03: true)
        let row = try XCTUnwrap(R1Replay.rows(from: [day("2026-12-02", tempDelta: 0.8, replayed: r)]).first)
        XCTAssertFalse(row.pushActual)
        let a = try XCTUnwrap(row.a)
        XCTAssertTrue(a.pushIfWatchNeverBlocks)
        XCTAssertFalse(a.pushIfWatchBlocksAtMagnitude)    // delta 0.8 >= 0.7
    }

    func testLowBaselineAndRecoveryMismatchMarkers() throws {
        let r = record("2026-12-02", recovery: -1, scores: scores(hrv: -1))
        let logged = record("2026-12-02", recovery: -2, scores: scores(hrv: -2))
        let row = try XCTUnwrap(R1Replay.rows(from: [day("2026-12-02", replayed: r, logged: logged, baselineDays: 13)]).first)
        XCTAssertTrue(row.lowBaseline)
        XCTAssertEqual(row.recoveryMismatch, true)
        let none = try XCTUnwrap(R1Replay.rows(from: [day("2026-12-02", replayed: r, baselineDays: 14)]).first)
        XCTAssertFalse(none.lowBaseline)
        XCTAssertNil(none.recoveryMismatch)
    }

    func testSelfCheckFailureWithholdsCounterfactuals() throws {
        // rawTruth deliberately wrong for these inputs.
        let bad = DailyVerdictRecord(dateISO: "2026-12-02", rawTotal: 0, rawRecovery: 0, rawTruth: .red,
                                     rawRecoveryTruth: .green, signalScores: scores())
        let rows = R1Replay.rows(from: [day("2026-12-02", replayed: bad)])
        XCTAssertFalse(rows[0].selfCheckOK)
        XCTAssertNil(rows[0].a); XCTAssertNil(rows[0].b); XCTAssertNil(rows[0].c)
        let out = R1Replay.lines(rows).joined(separator: "\n")
        XCTAssertTrue(out.contains("self-check: 0/1 rows match"), out)
        XCTAssertTrue(out.contains("2026-12-02"), out)
    }

    // MARK: replay over real engine + dump text

    func testReplayOverHistoryProducesOneRowPerDayWithFullSelfCheckAndStoresNothing() throws {
        let suite = UserDefaults(suiteName: SharedStore.appGroupID)
        let before = suite?.data(forKey: SharedStore.verdictLogKey)
        let history = ReadinessParityTests.fixtures[0].history          // 28 days
        let days = R1Replay.replay(history: history, log: [])
        XCTAssertEqual(days.count, history.count)
        XCTAssertEqual(days.first?.baselineDays, 1)
        XCTAssertEqual(days.last?.baselineDays, 27)
        let rows = R1Replay.rows(from: days)
        XCTAssertEqual(rows.filter(\.selfCheckOK).count, rows.count)
        let out = R1Replay.lines(rows).joined(separator: "\n")
        XCTAssertTrue(out.contains("self-check: 28/28 rows match"), out)
        XCTAssertTrue(out.contains("pain=0"), out)
        XCTAssertTrue(out.contains("LOW-BASELINE"), out)
        XCTAssertTrue(out.contains("days changed: A="), out)
        XCTAssertEqual(suite?.data(forKey: SharedStore.verdictLogKey), before, "replay must not write the log")
    }

    func testReplaySetsIsSickFromLogFlag() throws {
        let history = ReadinessParityTests.fixtures[0].history
        let target = history[history.count - 2].dayISO
        let sickRec = record(target, recovery: -4, scores: scores(), sick: true)
        let days = R1Replay.replay(history: history, log: [sickRec])
        XCTAssertEqual(days.first(where: { $0.dateISO == target })?.replayed.sick, true)
        XCTAssertEqual(days.last?.replayed.sick, false)
    }
}
#endif
