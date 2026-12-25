import XCTest
@testable import HealthDashboard

// Parity: DisplayedTruth.resolve (a copy of the hysteresis gate rule, fed only from verdict-log fields)
// must give the same truth as ReadinessEngine.evaluate() for the same day. The engine writes its raw
// verdict to the log and gates against wall-clock yesterday's record, so each case seeds yesterday's
// record, runs evaluate(), then resolves from the log's own record for today plus the seeded one.
final class DisplayedTruthTests: XCTestCase {

    private var saved: Data?
    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }

    override func setUp() {
        super.setUp()
        saved = suite?.data(forKey: SharedStore.verdictLogKey)
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
    }

    override func tearDown() {
        if let saved { suite?.set(saved, forKey: SharedStore.verdictLogKey) }
        else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        super.tearDown()
    }

    private func iso(daysAgo: Int) -> String {
        let cal = Calendar.current
        let d = cal.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    private func record(_ iso: String, raw: ReadinessStatus, recovery: ReadinessStatus) -> DailyVerdictRecord {
        DailyVerdictRecord(dateISO: iso, rawTotal: 0, rawRecovery: 0, rawTruth: raw, rawRecoveryTruth: recovery)
    }

    // Today's fixtures, by the raw verdict they must produce (guarded below, so an unreachable fixture
    // fails loudly instead of testing nothing).
    private func todayPoint(_ raw: ReadinessStatus) -> (DailyHealthPoint, ManualReadinessInputs) {
        switch raw {
        case .green:
            return (ReadinessParityTests.point(day: 28, rhr: 59, hrv: 36, sleep: 9.0, inBed: 9.5, rr: 13.5), .default)
        case .yellow:
            return (ReadinessParityTests.point(day: 28, rhr: 70, hrv: 25), .default)
        case .red:
            return (ReadinessParityTests.point(day: 28, rhr: 75, hrv: 14, sleep: 5.0, inBed: 7.5, rr: 17.5),
                    ManualReadinessInputs(painLevel: 0, isSick: true))
        }
    }

    /// Seeds yesterday (or nothing), runs the engine for a day whose raw verdict is `raw`, and checks
    /// that resolve() from the log's fields gives the engine's displayed truth.
    private func assertParity(raw: ReadinessStatus, previous: DailyVerdictRecord?,
                              expected: ReadinessStatus, _ label: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        if let previous { SharedStore.appendVerdictLog(previous) }

        let (today, manual) = todayPoint(raw)
        let history = (1...27).map { ReadinessParityTests.point(day: $0) } + [today]
        let result = ReadinessEngine.evaluate(history: history, manual: manual)

        XCTAssertEqual(result.rawTruth, raw, "\(label): fixture must produce raw \(raw)", file: file, line: line)
        XCTAssertEqual(result.truth, expected, "\(label): engine displayed truth", file: file, line: line)

        let written = SharedStore.loadVerdictLog().first { $0.dateISO == iso(daysAgo: 0) }
        XCTAssertNotNil(written, "\(label): the engine writes today's record", file: file, line: line)
        XCTAssertEqual(DisplayedTruth.resolve(raw: written?.rawTruth ?? .green, previous: previous),
                       result.truth, "\(label): resolve() must equal the engine's truth", file: file, line: line)
    }

    // Row 1: raw not green → displayed = raw, whatever yesterday was.
    func testRow1_rawYellowIsNeverGated() {
        assertParity(raw: .yellow, previous: record(iso(daysAgo: 1), raw: .green, recovery: .green),
                     expected: .yellow, "row1 yellow/prev green")
        assertParity(raw: .yellow, previous: nil, expected: .yellow, "row1 yellow/no prev")
    }

    func testRow1_rawRedIsNeverGated() {
        assertParity(raw: .red, previous: record(iso(daysAgo: 1), raw: .green, recovery: .green),
                     expected: .red, "row1 red/prev green")
        assertParity(raw: .red, previous: nil, expected: .red, "row1 red/no prev")
    }

    // Row 2: raw green, no record for yesterday → held at yellow (cold start).
    func testRow2_greenWithNoPreviousRecordIsHeld() {
        assertParity(raw: .green, previous: nil, expected: .yellow, "row2")
    }

    // Row 3: raw green, yesterday green → green.
    func testRow3_greenAfterGreenIsConfirmed() {
        assertParity(raw: .green, previous: record(iso(daysAgo: 1), raw: .green, recovery: .green),
                     expected: .green, "row3")
    }

    // Row 4: raw green, yesterday yellow/red caused by load alone → no hold.
    func testRow4_greenAfterLoadOriginIsNotHeld() {
        assertParity(raw: .green, previous: record(iso(daysAgo: 1), raw: .yellow, recovery: .green),
                     expected: .green, "row4 yellow")
        assertParity(raw: .green, previous: record(iso(daysAgo: 1), raw: .red, recovery: .green),
                     expected: .green, "row4 red")
    }

    // Row 5: raw green, yesterday yellow/red from recovery signals → held at yellow.
    func testRow5_greenAfterRecoveryOriginIsHeld() {
        assertParity(raw: .green, previous: record(iso(daysAgo: 1), raw: .yellow, recovery: .yellow),
                     expected: .yellow, "row5 yellow")
        assertParity(raw: .green, previous: record(iso(daysAgo: 1), raw: .red, recovery: .red),
                     expected: .yellow, "row5 red")
        assertParity(raw: .green, previous: record(iso(daysAgo: 1), raw: .yellow, recovery: .red),
                     expected: .yellow, "row5 yellow raw / red recovery")
    }

    // Row 6 (F-67): raw green, yesterday a floor-only yellow (illnessFloor true) → no hold.
    // illnessFloor false or nil stays row 5.
    func testRow6_greenAfterFloorOnlyYellowIsNotHeld() {
        func prev(_ floor: Bool?) -> DailyVerdictRecord {
            DailyVerdictRecord(dateISO: iso(daysAgo: 1), rawTotal: 4, rawRecovery: 4, rawTruth: .yellow,
                               rawRecoveryTruth: .yellow, illnessFloor: floor)
        }
        assertParity(raw: .green, previous: prev(true), expected: .green, "row6 floor true")
        assertParity(raw: .green, previous: prev(false), expected: .yellow, "row6 floor false")
        assertParity(raw: .green, previous: prev(nil), expected: .yellow, "row6 floor nil")
    }
}
