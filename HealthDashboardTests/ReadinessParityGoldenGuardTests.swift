import XCTest
import CryptoKit
@testable import HealthDashboard

/// R3 changed only `sleepDelta` in the parity goldens (hand-edited, not regenerated).
/// S3 B then retired the efficiency score: one fixture, green_missing_signals, lost its Sleep Efficiency
/// driver and "Sleep quality ↓" flag, and rawRecovery/rawTotal/totalScore went -1 to 0 (hand-edited).
/// This fails if any other golden key differs from main's golden (52dce04) plus those approved lines.
final class ReadinessParityGoldenGuardTests: XCTestCase {

    /// SHA-256 of the golden JSON text with every `"sleepDelta": …` line removed. Main's was f2baaf55…;
    /// this is main's plus the S3 B green_missing_signals edit above.
    private let mainHashWithoutSleepDelta =
        "56f1bbeba60597e4ac0760b69d218da0d688bb2c309a77bcfd8b7f6389ab601b"

    func testOnlySleepDeltaDiffersFromMainGolden() throws {
        let stripped = ReadinessParityGolden.json
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.contains("\"sleepDelta\":") }
            .joined(separator: "\n")
        let hash = SHA256.hash(data: Data(stripped.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hash, mainHashWithoutSleepDelta,
                       "A golden key other than sleepDelta changed vs main — do not regenerate goldens")
    }

    func testSleepDeltaGoldensAreSleepMinusFixedNeed() throws {
        let g = try JSONSerialization.jsonObject(with: Data(ReadinessParityGolden.json.utf8))
            as! [String: [String: Any]]
        let sleep: [String: Double] = ["green_missing_signals": 7.5, "red_recovery_cluster": 5.5]
        for (name, fx) in g {
            let d = try XCTUnwrap((fx["result"] as? [String: Any])?["sleepDelta"] as? Double, name)
            XCTAssertEqual(d, (sleep[name] ?? 8.0) - ReadinessTuning.sleepNeedHours, accuracy: 1e-9, name)
        }
    }
}
