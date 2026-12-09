import XCTest
@testable import HealthDashboard

#if DEBUG
// S3 commit A — the +1 long-sleep promotion is removed. Over 8.5 h is a weekend habit (70% Fri/Sat)
// with HRV +1.2% vs baseline, so it earns nothing. Short-sleep bands (R3, 7.5 h need) are unchanged.
// Baseline is ReadinessParityTests' 27 neutral days (sleep 8 / inBed 8.7); today's inBed = sleep + 0.7
// keeps efficiency at baseline so only the duration score moves.
final class S3SleepScoreTests: XCTestCase {

    private typealias P = ReadinessParityTests

    private func sleepScore(_ hours: Double, file: StaticString = #filePath, line: UInt = #line) throws -> (score: Int, driver: ReadinessDriver?) {
        let box = VerdictPersistence.Capture()
        let r = VerdictPersistence.$capture.withValue(box) {
            VerdictPersistence.withSuppressedPersistence {
                ReadinessEngine.evaluate(history: P.history(today: P.point(day: 28, sleep: hours, inBed: hours + 0.7)), manual: .default)
            }
        }
        let rec = try XCTUnwrap(box.record, file: file, line: line)
        return (try XCTUnwrap(rec.signalScores, file: file, line: line).sleep, r.drivers.first { $0.label == "Sleep" })
    }

    func testNineHoursScoresZeroNotPlusOne() throws {
        let o = try sleepScore(9.0)
        XCTAssertEqual(o.score, 0, "9.0 h is above need + margin: no promotion")
        XCTAssertNil(o.driver, "no positive Sleep driver")
    }

    func testTenHoursAndEightPointSixScoreZero() throws {
        XCTAssertEqual(try sleepScore(10.0).score, 0)
        XCTAssertEqual(try sleepScore(8.6).score, 0)
    }

    func testShortSleepBandsUnchanged() throws {
        XCTAssertEqual(try sleepScore(6.9).score, -1, "0.6 h short")
        XCTAssertEqual(try sleepScore(5.9).score, -2, "1.6 h short")
        XCTAssertEqual(try sleepScore(4.9).score, -3, "2.6 h short")
        XCTAssertEqual(try sleepScore(7.0).score, 0, "0.5 h short is the edge: 0")
    }

    func testAboveYourTargetReasonIsGone() throws {
        let r = ReadinessEngine.evaluate(history: P.history(today: P.point(day: 28, sleep: 9.0, inBed: 9.7)), manual: .default)
        XCTAssertFalse(r.drivers.contains { !$0.isNegative && $0.label == "Sleep" })
    }
}
#endif
