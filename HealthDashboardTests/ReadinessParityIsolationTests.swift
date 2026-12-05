import XCTest
@testable import HealthDashboard

// ReadinessParityTests clears today's mechanical-load key (Elite Performance App Group suite) for the
// duration of each test and restores it afterwards. This checks that, with a value planted for today.

final class ReadinessParityIsolationTests: XCTestCase {

    func testParitySetUpHidesTodaysMechanicalLoadAndTearDownRestoresIt() {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        let key = "mechanicalLoad." + f.string(from: Date())
        let suite = UserDefaults(suiteName: "group.com.markcalabrese.eliteperformance")
        let original = suite?.object(forKey: key)
        defer {
            if let original { suite?.set(original, forKey: key) } else { suite?.removeObject(forKey: key) }
        }
        suite?.set(23301.0, forKey: key)
        XCTAssertEqual(MechanicalLoadReader.read(for: Date()), 23301, "precondition: the planted value is visible")

        let parity = ReadinessParityTests()
        parity.setUp()
        XCTAssertEqual(MechanicalLoadReader.read(for: Date()), 0, "the parity run must see no load for today")
        parity.tearDown()

        XCTAssertEqual(MechanicalLoadReader.read(for: Date()), 23301, "tearDown puts the value back")
    }
}
