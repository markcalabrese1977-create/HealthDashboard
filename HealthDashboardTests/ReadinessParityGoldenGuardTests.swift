import XCTest
import CryptoKit
@testable import HealthDashboard

/// R3 changed only `sleepDelta` in the parity goldens (hand-edited, not regenerated).
/// S3 B then retired the efficiency score: one fixture, green_missing_signals, lost its Sleep Efficiency
/// driver and "Sleep quality ↓" flag, and rawRecovery/rawTotal/totalScore went -1 to 0 (hand-edited).
/// Both edits are in main as of the 2026-12-10 stack merge. F-54 (2026-12-20, load out of the verdict) then
/// changed exactly two fixtures, yellow_load_only and red_load_recovery_green (rawTotal, rawTruth, action,
/// actionTitle, actionMessage, totalScore; truth too on the red one), hand-edited to the engine's output.
/// This pins the parity golden as of F-54: it fails if any golden line other than `sleepDelta` changes. The
/// hash is a literal, not a live comparison with a branch; a deliberate golden change updates it in the same
/// commit, with the reason in the plan.
final class ReadinessParityGoldenGuardTests: XCTestCase {

    /// SHA-256 of the golden JSON text with every `"sleepDelta": …` line removed, as of F-54 on 2026-12-20
    /// (includes the S3 B edit and the two F-54 fixtures above). Before F-54: 56f1bbeb….
    private let f54HashWithoutSleepDelta =
        "bcffedce3770b22a5c2af7f611153dc642a745aec9a1caa56f3022d351d8766f"

    func testGoldenWithoutSleepDeltaMatchesThe20261220F54Pin() throws {
        let stripped = ReadinessParityGolden.json
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.contains("\"sleepDelta\":") }
            .joined(separator: "\n")
        let hash = SHA256.hash(data: Data(stripped.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hash, f54HashWithoutSleepDelta,
                       "A golden key other than sleepDelta changed since F-54 (2026-12-20) — do not regenerate goldens")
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
