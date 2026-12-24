import XCTest
@testable import HealthDashboard

/// `DivergenceReason`: why the pill colour (truth) differs from the recommended action. Every case is driven
/// through the real `ReadinessEngine.evaluate()`, so the predicate is checked against how the engine actually
/// builds `truth`, `rawTruth` and `action`.
final class DivergenceReasonTests: XCTestCase {

    private func point(day: Int, rhr: Double, hrv: Double, sleep: Double, inBed: Double) -> DailyHealthPoint {
        DailyHealthPoint(
            dayISO: String(format: "2026-05-%02d", day),
            restingHR: rhr, hrvMS: hrv, sleepHours: sleep, sleepInBedHours: inBed,
            respiratoryRate: 15, spo2Pct: 98, wristTempDeltaC: 0,
            steps: 8000, activeEnergyKcal: 500, exerciseMinutes: 45,
            standHours: 10, workoutCount: 1, workoutMinutes: 60, workoutEnergyKcal: 400,
            dailyTrimp: nil, bodyWeightLb: nil, bodyFatPct: nil, leanMassLb: nil)
    }

    /// 27 neutral days, then a day: `good` = recovery +3 (HRV +10%, RHR -3 bpm, sleep above baseline), which
    /// is a raw green; otherwise a day that scores red on its own (HRV -20%, RHR +6, short sleep).
    private func history(good: Bool) -> [DailyHealthPoint] {
        var pts = (1...27).map { point(day: $0, rhr: 65, hrv: 30, sleep: 8, inBed: 8.7) }
        pts.append(good ? point(day: 28, rhr: 62, hrv: 33, sleep: 9.0, inBed: 9.7)
                        : point(day: 28, rhr: 71, hrv: 24, sleep: 5.5, inBed: 6.5))
        return pts
    }

    private func clearLog() {
        UserDefaults(suiteName: SharedStore.appGroupID)?.removeObject(forKey: SharedStore.verdictLogKey)
    }

    private func seedGreenYesterday() {
        clearLog()
        let y = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        let c = Calendar.current.dateComponents([.year, .month, .day], from: y)
        SharedStore.appendVerdictLog(DailyVerdictRecord(
            dateISO: String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1),
            rawTotal: 4, rawRecovery: 4, rawTruth: .green, rawRecoveryTruth: .green))
    }

    override func setUp() { super.setUp(); clearLog() }
    override func tearDown() { clearLog(); super.tearDown() }

    private func evaluate(good: Bool, manual: ManualReadinessInputs, seedGreen: Bool)
        -> (result: ReadinessResult, reason: DivergenceReason?) {
        if seedGreen { seedGreenYesterday() } else { clearLog() }
        let r = ReadinessEngine.evaluate(history: history(good: good), manual: manual)
        return (r, DivergenceReason.make(result: r, manual: manual))
    }

    func testAgreeingVerdictAndActionHaveNoReason() {
        let o = evaluate(good: true, manual: .default, seedGreen: true)
        XCTAssertEqual(o.result.truth, .green)
        XCTAssertEqual(o.result.action, .green)
        XCTAssertNil(o.reason)
    }

    /// F-18: an empty log is a first run; the hold stays but no longer claims yesterday caused it.
    func testFirstRunHoldReadsConfirmingFirstDay() {
        let o = evaluate(good: true, manual: .default, seedGreen: false)   // empty log: first-run hold
        XCTAssertEqual(o.result.rawTruth, .green)
        XCTAssertEqual(o.result.truth, .yellow)
        XCTAssertEqual(o.result.action, .green)
        XCTAssertEqual(o.reason, .firstRunHold)
        XCTAssertEqual(o.reason?.text, "Confirming: first day of data")
        XCTAssertEqual(o.reason?.shortText, "Confirming")
    }

    func testSickReportedOnAGreenDay() {
        let o = evaluate(good: true, manual: ManualReadinessInputs(painLevel: 0, isSick: true), seedGreen: true)
        XCTAssertEqual(o.result.action, .red)
        XCTAssertNotEqual(o.result.truth, .red)
        XCTAssertEqual(o.reason, .sick)
        XCTAssertEqual(o.reason?.text, "Sick reported")
    }

    func testPain7ReportedWithItsLevel() {
        let o = evaluate(good: true, manual: ManualReadinessInputs(painLevel: 7, isSick: false), seedGreen: true)
        XCTAssertEqual(o.result.action, .red)
        XCTAssertEqual(o.reason, .pain(7))
        XCTAssertEqual(o.reason?.text, "Pain reported (7/10)")
    }

    func testPain6DoesNotForceRedSoThereIsNoReason() {
        let o = evaluate(good: true, manual: ManualReadinessInputs(painLevel: 6, isSick: false), seedGreen: true)
        XCTAssertEqual(o.result.action, o.result.truth)
        XCTAssertNil(o.reason)
    }

    /// Through the engine, sick + pain 9 scores -7 and the pill is already red (nothing to explain), so the
    /// precedence is pinned on the predicate with the colours the engine would produce for a milder day.
    func testSickWinsOverPain() {
        XCTAssertEqual(DivergenceReason.make(truth: .yellow, rawTruth: .yellow, action: .red,
                                             manual: ManualReadinessInputs(painLevel: 9, isSick: true)), .sick)
        let o = evaluate(good: true, manual: ManualReadinessInputs(painLevel: 9, isSick: true), seedGreen: true)
        XCTAssertEqual(o.result.truth, .red)
        XCTAssertNil(o.reason, "already red: the pill says it")
    }

    func testSickBeatsAHoldOnTheSameDay() {
        let o = evaluate(good: true, manual: ManualReadinessInputs(painLevel: 0, isSick: true), seedGreen: false)
        XCTAssertEqual(o.result.truth, .yellow, "the gate also held this day")
        XCTAssertEqual(o.reason, .sick, "the report is the more important reason")
    }

    func testAlreadyRedWithSickHasNothingToExplain() {
        let o = evaluate(good: false, manual: ManualReadinessInputs(painLevel: 0, isSick: true), seedGreen: true)
        XCTAssertEqual(o.result.truth, .red)
        XCTAssertEqual(o.result.action, .red)
        XCTAssertNil(o.reason, "the pill already says red")
    }

    func testReasonSurvivesTheWatchPayloadAndOldPayloadsDecodeAsNil() throws {
        let o = evaluate(good: true, manual: ManualReadinessInputs(painLevel: 8, isSick: false), seedGreen: true)
        let payload = WatchPayload(result: o.result, last7Days: [], updatedAt: Date(), divergenceReason: o.reason)
        let decoded = try JSONDecoder().decode(WatchPayload.self, from: JSONEncoder().encode(payload))
        XCTAssertEqual(decoded.divergenceReason, .pain(8))

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        json.removeValue(forKey: "divergenceReason")
        let old = try JSONDecoder().decode(WatchPayload.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.divergenceReason)
    }
}
