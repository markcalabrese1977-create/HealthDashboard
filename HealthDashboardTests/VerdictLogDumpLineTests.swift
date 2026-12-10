import XCTest
@testable import HealthDashboard

final class VerdictLogDumpLineTests: XCTestCase {

    func testLineWithScoresAppendsThem() {
        let s = SignalScores(hrv: -1, rhr: 0, sleep: -1, sleepEff: 0, temp: -3, spo2: 0, rr: 0,
                             pain: 0, sick: 0, convergenceBonus: 0, loadMod: 0)
        let rec = DailyVerdictRecord(dateISO: "2026-12-06", rawTotal: -5, rawRecovery: -5, rawTruth: .yellow,
                                     tempUp03: true, rawRecoveryTruth: .yellow, signalScores: s)
        XCTAssertEqual(SharedStore.verdictLogLine(rec),
                       "  2026-12-06 | yellow | total=-5 | recovery=-5 | [tempUp03] "
                       + "| scores hrv=-1 rhr=0 sleep=-1 eff=0 temp=-3 spo2=0 rr=0 pain=0 sick=0 conv=0 load=0")
    }

    func testLineWithoutScoresSaysNotAvailable() {
        let rec = DailyVerdictRecord(dateISO: "2026-12-05", rawTotal: 0, rawRecovery: nil, rawTruth: .green,
                                     rawRecoveryTruth: .green)
        XCTAssertEqual(SharedStore.verdictLogLine(rec),
                       "  2026-12-05 | green | total=0 | recovery=nil | [—] | scores n/a")
    }

    // R1 fields: appended when present, nothing when both are nil.

    func testLineAppendsTempCorroboratedAndPreR1WhenPresent() {
        let rec = DailyVerdictRecord(dateISO: "2026-12-06", rawTotal: -3, rawRecovery: -3, rawTruth: .green,
                                     tempUp03: true, rawRecoveryTruth: .green,
                                     tempCorroborated: false, preR1RawTruth: .yellow)
        XCTAssertEqual(SharedStore.verdictLogLine(rec),
                       "  2026-12-06 | green | total=-3 | recovery=-3 | [tempUp03] | scores n/a | temp corr=false preR1=yellow")
    }

    func testLineAppendsOnlyThePresentR1Field() {
        let a = DailyVerdictRecord(dateISO: "2026-12-06", rawTotal: 0, rawRecovery: 0, rawTruth: .green,
                                   rawRecoveryTruth: .green, tempCorroborated: true)
        XCTAssertEqual(SharedStore.verdictLogLine(a),
                       "  2026-12-06 | green | total=0 | recovery=0 | [—] | scores n/a | temp corr=true")
        let b = DailyVerdictRecord(dateISO: "2026-12-06", rawTotal: 0, rawRecovery: 0, rawTruth: .green,
                                   rawRecoveryTruth: .green, preR1RawTruth: .green)
        XCTAssertEqual(SharedStore.verdictLogLine(b),
                       "  2026-12-06 | green | total=0 | recovery=0 | [—] | scores n/a | preR1=green")
    }
}
