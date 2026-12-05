import HealthKit

// App-target only. What a background (observer) delivery may do before it touches HealthKit.
// The observer never calls requestAuthorization(): from the background the permission sheet cannot be
// shown, so the call would simply wait. It reads the request status instead (which never shows UI) and
// leaves the prompt to the foreground UI path.

enum ObserverPreflight {

    enum Decision: Equatable {
        case proceed
        /// Device locked: protected health data is inaccessible.
        case protectedDataUnavailable
        /// A prompt would be needed (or the status could not be read): do nothing in the background.
        case authorizationNeeded
    }

    static let authorizationNeededOutcome = "authorizationNeeded"

    /// - Parameter requestStatus: nil when the status could not be read.
    static func decide(protectedDataAvailable: Bool, requestStatus: HKAuthorizationRequestStatus?) -> Decision {
        guard protectedDataAvailable else { return .protectedDataUnavailable }
        guard requestStatus == .unnecessary else { return .authorizationNeeded }
        return .proceed
    }
}
