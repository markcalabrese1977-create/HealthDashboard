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
}
