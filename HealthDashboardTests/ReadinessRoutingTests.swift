import XCTest
@testable import HealthDashboard

// F-56: card routing once the four load states (yellowLoad, yellowLoadMinorDrivers, redLoad, greenNoPushLoad)
// and canPushKeyLiftWithoutLoad are gone. Since F-54 the engine's rawRecoveryTruth equals rawTruth and push no
// longer reads load, so those states had no engine input left; this pins what each former input now shows.
// Replaces the routing, precedence and driver-row tests of the three deleted load-state test files.
final class ReadinessRoutingTests: XCTestCase {

    private static let labels = ["HRV", "Sleep", "RHR"]
    private let manualOff = ManualReadinessInputs.default

    private func driver(_ label: String, negative: Bool) -> ReadinessDriver {
        ReadinessDriver(label: label, impact: 1, isNegative: negative, reason: "Off from baseline.", consecutiveDays: 0)
    }

    private func card(action: ReadinessStatus, recovery: ReadinessStatus?, negatives: Int, total: Int? = nil,
                      canPush: Bool = false, confidence: ReadinessConfidence = .high) -> ReadinessResult {
        var r = ReadinessResult.empty
        r.action = action
        r.truth = action        // action == truth: no gate hold in this matrix
        r.rawTruth = action
        r.rawRecoveryTruth = recovery
        r.confidence = confidence
        let n = total ?? negatives
        r.drivers = (0..<n).map { driver(Self.labels[$0], negative: $0 < negatives) }
        r.canPushKeyLift = canPush
        return r
    }

    // MARK: Routing matrix (columns: negative-driver counts 0, 1, 2, 3). rawRecoveryTruth is no longer read.

    private typealias S = ReadinessMessageState
    private let table: [(action: ReadinessStatus, expected: [S])] = [
        (.green,  [.greenNoPush, .greenNoPush, .greenNoPush, .greenNoPush]),        // canPushKeyLift false
        (.yellow, [.yellowIsolated, .yellowIsolated, .yellowCluster, .yellowCluster]),
        (.red,    [.red, .red, .red, .red]),
    ]

    func testRoutingMatrixIgnoresRecoveryTruth() {
        for row in table {
            for recovery in [ReadinessStatus.green, .yellow, .red, nil] as [ReadinessStatus?] {
                for negatives in 0...3 {
                    XCTAssertEqual(card(action: row.action, recovery: recovery, negatives: negatives).resolveMessageState(manual: manualOff),
                                   row.expected[negatives],
                                   "action=\(row.action) recovery=\(String(describing: recovery)) negatives=\(negatives)")
                }
            }
        }
    }

    func testGreenPushRoutesToGreenPush() {
        XCTAssertEqual(card(action: .green, recovery: .green, negatives: 0, canPush: true).resolveMessageState(manual: manualOff), .greenPush)
    }

    // MARK: Precedence

    func testSickAndHighPainBeatYellowAndRed() {
        for action in [ReadinessStatus.yellow, .red] {
            let r = card(action: action, recovery: .green, negatives: 2)
            XCTAssertEqual(r.resolveMessageState(manual: ManualReadinessInputs(painLevel: 0, isSick: true)), .sick)
            XCTAssertEqual(r.resolveMessageState(manual: ManualReadinessInputs(painLevel: 7, isSick: false)), .highPain)
        }
        XCTAssertEqual(card(action: .yellow, recovery: .green, negatives: 2)
            .resolveMessageState(manual: ManualReadinessInputs(painLevel: 6, isSick: false)), .yellowCluster,
                       "pain 6 is below the override threshold")
    }

    func testGateHoldBeatsGreenNoPush() {
        var r = card(action: .green, recovery: .green, negatives: 0)
        r.truth = .yellow; r.rawTruth = .green
        XCTAssertEqual(r.resolveMessageState(manual: manualOff), .gateHold)
    }

    // MARK: Copy of the states that remain

    func testRemainingStatesKeepTheirCopy() {
        let iso = card(action: .yellow, recovery: .yellow, negatives: 1).presentation(manual: manualOff)
        XCTAssertEqual(iso.subline, "Do not push today")
        XCTAssertEqual(iso.explanation, "HRV is down without a broader recovery collapse. Train with guardrails and avoid pushing.")
        let none = card(action: .yellow, recovery: .green, negatives: 0).presentation(manual: manualOff)
        XCTAssertEqual(none.explanation, "One recovery signal is off. This isn’t a full recovery issue, but it’s not a push day either.")
        XCTAssertEqual(card(action: .yellow, recovery: .green, negatives: 2).presentation(manual: manualOff).subline, "Reduce effort today")
        let red = card(action: .red, recovery: .green, negatives: 2).presentation(manual: manualOff)
        XCTAssertEqual(red.subline, "Recovery is compromised")
        XCTAssertNotEqual(red.headline, "Heavy load today")
        let g = card(action: .green, recovery: .green, negatives: 0).presentation(manual: manualOff)
        XCTAssertEqual(g.explanation, "Recovery is stable, but not strong enough to justify pushing. Run the plan cleanly.")
        XCTAssertEqual(g.driverLine, "Driver: Stable, not elevated")
        for p in [iso, none, red, g] { XCTAssertFalse(p.driverLine.contains("Elevated training load"), p.driverLine) }
    }

    // MARK: Driver-row tone (no load-origin calm any more)

    func testDriverRowTone() {
        XCTAssertEqual(card(action: .yellow, recovery: .green, negatives: 2, total: 3).driverDisplays(manual: manualOff).map(\.sentiment),
                       [.warn, .warn, .positive])
        XCTAssertEqual(card(action: .red, recovery: .green, negatives: 2).driverDisplays(manual: manualOff).map(\.sentiment), [.warn, .warn])
        XCTAssertEqual(card(action: .green, recovery: .green, negatives: 2).driverDisplays(manual: manualOff).map(\.sentiment), [.calm, .calm])
        XCTAssertEqual(card(action: .yellow, recovery: .green, negatives: 2)
            .driverDisplays(manual: ManualReadinessInputs(painLevel: 0, isSick: true)).map(\.sentiment), [.warn, .warn])
    }

    // MARK: Engine shapes

    private func history(hrv: Double, rhr: Double, sleep: Double, inBed: Double,
                         trimp: Double?, baselineTrimp: Double?, yesterdayRR: Double = 15) -> [DailyHealthPoint] {
        func pt(_ d: Int, _ rhr: Double, _ hrv: Double, _ sleep: Double, _ inBed: Double, _ rr: Double, _ trimp: Double?) -> DailyHealthPoint {
            DailyHealthPoint(dayISO: String(format: "2026-05-%02d", d), restingHR: rhr, hrvMS: hrv,
                             sleepHours: sleep, sleepInBedHours: inBed, respiratoryRate: rr, spo2Pct: 98,
                             wristTempDeltaC: 0.0, steps: 8000, activeEnergyKcal: 500, exerciseMinutes: 45,
                             standHours: 10, workoutCount: 1, workoutMinutes: 60, workoutEnergyKcal: 400,
                             dailyTrimp: trimp, bodyWeightLb: nil, bodyFatPct: nil, leanMassLb: nil)
        }
        var pts = (1...27).map { pt($0, 65, 30, 8, 8.7, $0 == 27 ? yesterdayRR : 15, baselineTrimp) }
        pts.append(pt(28, rhr, hrv, sleep, inBed, 15, trimp))
        return pts
    }

    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedLog: Data?
    override func setUp() { super.setUp(); savedLog = suite?.data(forKey: SharedStore.verdictLogKey) }
    override func tearDown() {
        if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) } else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        super.tearDown()
    }

    private func seedGreenYesterday() {
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        let y = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        let c = Calendar.current.dateComponents([.year, .month, .day], from: y)
        SharedStore.appendVerdictLog(
            DailyVerdictRecord(dateISO: String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1),
                               rawTotal: 4, rawRecovery: 4, rawTruth: .green, rawRecoveryTruth: .green))
    }

    /// Real 10-24 shape (recovery +3, load -3): a push day since F-54.
    func testEngineLoadHeavyShapeIsAPushDay() {
        seedGreenYesterday()
        let r = ReadinessEngine.evaluate(history: history(hrv: 33, rhr: 62, sleep: 9.0, inBed: 9.7, trimp: 70, baselineTrimp: 30),
                                         manual: manualOff)
        XCTAssertTrue(r.canPushKeyLift)
        XCTAssertEqual(r.resolveMessageState(manual: manualOff), .greenPush)
    }

    /// rrUp10 only: green, push blocked by the flag.
    func testEngineFlagBlockedShapeIsGreenNoPush() {
        seedGreenYesterday()
        let r = ReadinessEngine.evaluate(history: history(hrv: 30, rhr: 65, sleep: 8.0, inBed: 8.7, trimp: nil, baselineTrimp: nil, yesterdayRR: 17.2),
                                         manual: manualOff)
        XCTAssertFalse(r.canPushKeyLift)
        XCTAssertEqual(r.resolveMessageState(manual: manualOff), .greenNoPush)
    }

    func testEngineRecoveryCausedRedKeepsRedCopy() throws {
        let f = try XCTUnwrap(ReadinessParityTests.fixtures.first { $0.name == "red_recovery_cluster" })
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        let r = ReadinessEngine.evaluate(history: f.history, manual: f.manual)
        XCTAssertEqual(r.action, .red)
        XCTAssertEqual(r.presentation(manual: f.manual).subline, "Recovery is compromised")
    }

    /// Old JSON that still carries the deleted field decodes (the key is ignored).
    func testResultJSONWithTheDeletedFieldStillDecodes() throws {
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(ReadinessResult.empty)) as? [String: Any])
        json["canPushKeyLiftWithoutLoad"] = true
        let back = try JSONDecoder().decode(ReadinessResult.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(back, ReadinessResult.empty)
    }
}
