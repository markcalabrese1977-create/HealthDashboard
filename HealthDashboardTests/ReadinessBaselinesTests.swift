import XCTest
@testable import HealthDashboard

// R0 commit 2: ReadinessResult carries the baselines evaluate() already computes. Each expected value
// below is computed here, independently, from the fixture history (median of the 28 days before today).
final class ReadinessBaselinesTests: XCTestCase {

    private func median(_ xs: [Double]) -> Double? {
        let s = xs.sorted()
        guard !s.isEmpty else { return nil }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// 30 varied prior days (the 28-day window drops days 1-2) + today.
    private func variedHistory() -> [DailyHealthPoint] {
        var prior: [DailyHealthPoint] = []
        for d in 1...30 {
            let x = Double(d)
            let rhr: Double = d == 10 ? 120 : 58 + Double(d % 7)           // day 10 implausible (> 110)
            let hrv: Double = d == 12 ? 300 : 30 + Double((d * 3) % 11)    // day 12 implausible (> 250)
            let sleep: Double = 6.5 + Double(d % 4) * 0.5
            let rr: Double = 14 + Double(d % 5) * 0.3
            let temp: Double = 36.2 + Double(d % 6) * 0.1
            let spo2: Double = 96 + Double(d % 4)
            var trimp: Double? = 40 + x
            if d % 5 == 0 { trimp = 0 }       // zero and nil are filtered out of the baseline
            if d % 3 == 0 { trimp = nil }
            prior.append(ReadinessParityTests.point(day: d, rhr: rhr, hrv: hrv, sleep: sleep, rr: rr,
                                                    temp: temp, spo2: spo2, trimp: trimp))
        }
        let today = ReadinessParityTests.point(day: 31, rhr: 62, hrv: 33, sleep: 7.0, rr: 14.5,
                                               temp: 36.4, spo2: 97, trimp: 70)
        return prior + [today]
    }

    func testBaselinesEqualIndependentMedians() throws {
        let h = variedHistory()
        let r = ReadinessEngine.evaluate(history: h, manual: .default)
        let window = Array(h.dropLast().suffix(28))

        XCTAssertEqual(try XCTUnwrap(r.rhrBase),
                       try XCTUnwrap(median(window.compactMap(\.restingHR).filter { $0 >= 35 && $0 <= 110 })))
        XCTAssertEqual(try XCTUnwrap(r.hrvBase),
                       try XCTUnwrap(median(window.compactMap(\.hrvMS).filter { $0 >= 5 && $0 <= 250 })))
        XCTAssertEqual(try XCTUnwrap(r.tempBase), try XCTUnwrap(median(window.compactMap(\.wristTempDeltaC))))
        XCTAssertEqual(try XCTUnwrap(r.rrBase), try XCTUnwrap(median(window.compactMap(\.respiratoryRate))))
        XCTAssertEqual(try XCTUnwrap(r.spo2Base), try XCTUnwrap(median(window.compactMap(\.spo2Pct))))
        XCTAssertEqual(try XCTUnwrap(r.trimpBase),
                       try XCTUnwrap(median(window.compactMap(\.dailyTrimp).filter { $0 > 0 })))

        // sleepTarget is not a plain median: pin the identity the engine already exposes instead.
        let sleepTarget = try XCTUnwrap(r.sleepTarget)
        XCTAssertEqual(try XCTUnwrap(r.sleepDelta), try XCTUnwrap(h.last?.sleepHours) - sleepTarget, accuracy: 1e-12)
    }

    func testTempBaselineIsNilBelowThreeSamples() throws {
        // Only 2 baseline days carry a wrist-temp value.
        var h = (1...10).map { ReadinessParityTests.point(day: $0, temp: $0 <= 2 ? 36.5 : nil) }
        h.append(ReadinessParityTests.point(day: 11, temp: 36.6))
        let r = ReadinessEngine.evaluate(history: h, manual: .default)
        XCTAssertNil(r.tempBase)
        XCTAssertNotNil(r.rhrBase)
    }

    func testNilOnEmptyAndOnLegacyJSON() throws {
        let e = ReadinessResult.empty
        XCTAssertNil(e.rhrBase); XCTAssertNil(e.hrvBase); XCTAssertNil(e.sleepTarget); XCTAssertNil(e.tempBase)
        XCTAssertNil(e.rrBase); XCTAssertNil(e.spo2Base); XCTAssertNil(e.trimpBase)
        let legacy = try JSONEncoder().encode(e)   // nil optionals are omitted: same shape as pre-change JSON
        XCTAssertEqual(try JSONDecoder().decode(ReadinessResult.self, from: legacy), e)
    }
}
