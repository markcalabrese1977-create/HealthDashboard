import XCTest
@testable import HealthDashboard

final class ReadinessTuningTests: XCTestCase {
    func testShadowPainThresholdMatchesEngineForceRedThreshold() {
        XCTAssertEqual(ShadowTuning.painSymptomThreshold, ReadinessTuning.painForceRedMinLevel)
    }
}
