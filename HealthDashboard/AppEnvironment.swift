import Foundation

// App-target only. The one place that knows whether this process is an XCTest host.
//
// When the unit tests run, the app is launched as the test host and, left alone, starts its own
// HealthKit work: the launch refresh and the background observers. That work shares HealthKitManager's
// single in-flight fetch with the tests, so a test could join the host's real fetch instead of starting
// the fake one it set up (HealthKitFetchAbandonTests flaked this way). A normal launch is unaffected.

enum AppEnvironment {
    static let isRunningTests: Bool =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || NSClassFromString("XCTestCase") != nil
}
