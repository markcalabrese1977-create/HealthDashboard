import XCTest
@testable import HealthDashboard

// R0 commit 3: DailyVerdictRecord.signalScores — per-signal integer scores, additive and decode-safe.
final class SignalScoresTests: XCTestCase {

    func testPreChangeRecordDecodesWithNilSignalScores() throws {
        // A record as written before the field existed: no "signalScores" key.
        let json = #"""
        {"dateISO":"2026-05-01","rawTotal":-2,"rawRecovery":-1,"rawTruth":"yellow",
         "hrvDown10":true,"hrvDownTrend":false,"hrvConcern":true,"rhrUp4":false,"sleepShort1":false,
         "tempUp03":false,"rrUp10":false,"sleepEffLow":false,"sick":false,"rawRecoveryTruth":"green"}
        """#
        let rec = try JSONDecoder().decode(DailyVerdictRecord.self, from: Data(json.utf8))
        XCTAssertNil(rec.signalScores)
        XCTAssertEqual(rec.rawTotal, -2)
        XCTAssertEqual(rec.rawRecoveryTruth, .green)
    }

    func testSignalScoresRoundTrips() throws {
        let s = SignalScores(hrv: -1, rhr: 0, sleep: 1, sleepEff: 0, temp: -2, spo2: 0, rr: -1,
                             pain: 0, sick: 0, convergenceBonus: -1, loadMod: -2)
        let rec = DailyVerdictRecord(dateISO: "2026-05-01", rawTotal: -6, rawRecovery: -4, rawTruth: .yellow,
                                     rawRecoveryTruth: .yellow, signalScores: s)
        let back = try JSONDecoder().decode(DailyVerdictRecord.self, from: JSONEncoder().encode(rec))
        XCTAssertEqual(back, rec)
        XCTAssertEqual(back.signalScores, s)
    }

    func testSumIdentityHoldsOnEveryParityFixture() throws {
        for f in ReadinessParityTests.fixtures {
            UserDefaults(suiteName: SharedStore.appGroupID)?.removeObject(forKey: SharedStore.verdictLogKey)
            _ = ReadinessEngine.evaluate(history: f.history, manual: f.manual)
            let rec = try XCTUnwrap(SharedStore.loadVerdictLog().last, f.name)
            let s = try XCTUnwrap(rec.signalScores, "\(f.name): signalScores not logged")
            let recovery = s.hrv + s.rhr + s.sleep + (s.effScored == false ? 0 : s.sleepEff) + s.temp + s.spo2 + s.rr
                + s.pain + s.sick + s.convergenceBonus
            XCTAssertEqual(recovery, rec.rawRecovery, "\(f.name): signals != rawRecovery")
            // F-54: the load term is logged but not in the total; the old rule's total keeps it.
            XCTAssertEqual(s.loadScored, false, f.name)
            XCTAssertEqual(rec.rawRecovery, rec.rawTotal, "\(f.name): rawTotal != rawRecovery")
            XCTAssertEqual(recovery + s.loadMod, rec.oldRuleTotal, "\(f.name): recovery + loadMod != oldRuleTotal")
        }
    }

    func testIdentityCoversConvergenceAndLoadFixtures() throws {
        // Guard against a vacuous pass: at least one fixture exercises a convergence bonus and one a load term.
        var sawConvergence = false, sawLoad = false
        for f in ReadinessParityTests.fixtures {
            UserDefaults(suiteName: SharedStore.appGroupID)?.removeObject(forKey: SharedStore.verdictLogKey)
            _ = ReadinessEngine.evaluate(history: f.history, manual: f.manual)
            let s = try XCTUnwrap(SharedStore.loadVerdictLog().last?.signalScores, f.name)
            if s.convergenceBonus != 0 { sawConvergence = true }
            if s.loadMod != 0 { sawLoad = true }
        }
        XCTAssertTrue(sawConvergence)
        XCTAssertTrue(sawLoad)
    }
}
