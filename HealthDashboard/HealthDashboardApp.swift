import SwiftUI
import SwiftData
import HealthKit
import WidgetKit

@main
struct HealthDashboardApp: App {

    var sharedModelContainer: ModelContainer = {
        let schema = Schema([Item.self])
        let modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            return try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    private let store = HKHealthStore()

    init() {
        // F-59: settle the morning verdict on the first verdict-log write at or after the cutoff. Not under
        // XCTest: tests install the hook themselves, so a suite run after 11:00 never writes the store.
        if !AppEnvironment.isRunningTests {
            VerdictLogWriteHook.beforeUpsert = { incoming, logBefore, now in
                SelfReportStore.captureSettle(now: now, incomingDateISO: incoming.dateISO, logBefore: logBefore)
            }
        }
        setupHealthKitBackgroundDelivery()
        _ = WatchSessionManager.shared   // activate WCSession early so it's ready by the first backfill
        #if DEBUG
        Task { await HealthKitManager.shared.logAuthorizationStatusOnce() }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(sharedModelContainer)
    }

    private func setupHealthKitBackgroundDelivery() {
        // As an XCTest host the app must not start its own HealthKit observers (see AppEnvironment).
        guard !AppEnvironment.isRunningTests else { return }
        guard HKHealthStore.isHealthDataAvailable() else { return }

        let quantityTypes: [HKQuantityTypeIdentifier] = [
            .heartRateVariabilitySDNN,
            .restingHeartRate,
            .oxygenSaturation,
            .respiratoryRate
        ]

        var sampleTypes: [HKSampleType] = quantityTypes.compactMap {
            HKObjectType.quantityType(forIdentifier: $0)
        }
        if let sleepType = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) {
            sampleTypes.append(sleepType)
        }

        for type in sampleTypes {
            // Register for background delivery
            store.enableBackgroundDelivery(for: type, frequency: .immediate) { success, error in
                if let error {
                    print("⚠️ Background delivery failed for \(type): \(error)")
                }
            }

            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, completionHandler, error in
                // The completion handler is called exactly once on EVERY path (error, early exit, normal
                // finish): after the work, or after ObserverTuning.completionTimeoutSeconds, whichever
                // comes first. HealthKit may stop delivering if it is never called.
                let gate = ObserverCompletionGate(completion: completionHandler)
                guard error == nil else {
                    gate.complete(.error)
                    #if DEBUG
                    // No fetch is attempted; record that HealthKit itself reported an error.
                    let described = error.map(RefreshDurationLog.describe)
                    Task { @MainActor in
                        let state = AppStateSnapshot.current()
                        RefreshDurationLog.record(RefreshDurationEntry(
                            date: Date(), ms: 0, outcome: RefreshDurationLog.observerErrorOutcome,
                            source: RefreshSource.observer.rawValue, joined: false,
                            appStateStart: state.appState, appStateEnd: state.appState,
                            protectedDataAtStart: state.protectedDataAvailable,
                            protectedDataAtEnd: state.protectedDataAvailable,
                            completedBy: ObserverCompletionGate.Reason.error.rawValue,
                            errorDescription: described))
                    }
                    #endif
                    return
                }
                gate.armTimeout(seconds: ObserverTuning.completionTimeoutSeconds)

                Task.detached(priority: .utility) {
                    defer { gate.complete(.work) }

                    // Preflight: locked device, or a permission prompt that the background cannot show.
                    // The observer never calls requestAuthorization(); it only reads the request status.
                    let startState = await AppStateSnapshot.current()
                    // Marker first (before any HealthKit work): a run killed before it logs shows up in the dump.
                    let markerID = RunMarkers.begin(source: RefreshSource.observer.rawValue, state: startState)
                    defer { RunMarkers.finish(markerID) }
                    let requestStatus = try? await HealthKitManager.shared.authorizationRequestStatus()
                    #if DEBUG
                    // Duration of the observer-path fetch, logged like the UI path (no timeout here).
                    let clock = ContinuousClock()
                    let started = clock.now
                    var joined = false
                    func logDuration(_ outcome: String, scope: String? = nil, error: Error? = nil) async {
                        let endState = await AppStateSnapshot.current()
                        await RefreshDurationLog.record(RefreshDurationEntry(
                            date: Date(),
                            ms: RefreshDurationLog.milliseconds(started.duration(to: clock.now)),
                            outcome: outcome, source: RefreshSource.observer.rawValue, joined: joined,
                            appStateStart: startState.appState, appStateEnd: endState.appState,
                            protectedDataAtStart: startState.protectedDataAvailable,
                            protectedDataAtEnd: endState.protectedDataAvailable,
                            // nil = nobody has called the handler yet, so the work is the one finishing it.
                            completedBy: (gate.completedBy ?? .work).rawValue,
                            errorDescription: error.map(RefreshDurationLog.describe),
                            scope: scope))
                    }
                    #endif
                    switch ObserverPreflight.decide(protectedDataAvailable: startState.protectedDataAvailable,
                                                    requestStatus: requestStatus) {
                    case .proceed:
                        break
                    case .protectedDataUnavailable:
                        gate.complete(.earlyExit)
                        #if DEBUG
                        await logDuration(RefreshDurationLog.protectedDataUnavailableOutcome)
                        #endif
                        return
                    case .authorizationNeeded:
                        #if DEBUG
                        print("🔐 Background delivery skipped: authorization request status=\(String(describing: requestStatus))")
                        #endif
                        gate.complete(.earlyExit)
                        #if DEBUG
                        await logDuration(ObserverPreflight.authorizationNeededOutcome)
                        #endif
                        return
                    }

                    // Background only: a delivery while the app is on screen takes the full fetch.
                    let background = startState.appState == "background"

                    // Hold a background task assertion around the fetch and the saves.
                    let backgroundID = await BackgroundWork.shared.begin(name: "observer-fetch") {
                        HealthKitManager.shared.abandonInFlightLast28DaysFetch()
                    }
                    do {
                        #if DEBUG
                        let fetched = try await HealthKitManager.shared.fetchLast28DaysWithGeneration(didJoinExisting: { joined = $0 }, background: background)
                        await logDuration("success", scope: HealthKitManager.shared.lastStartedScope?.label)
                        #else
                        let fetched = try await HealthKitManager.shared.fetchLast28DaysWithGeneration(background: background)
                        #endif
                        // Headless (no ContentView on screen): the shared pipeline saves, evaluates and
                        // refreshes the widget. A joiner of a fetch another caller already ingested
                        // gets that result back and runs nothing.
                        await RefreshPipeline.shared.ingest(points: fetched.points,
                                                            generation: fetched.generation, source: .observer)
                    } catch {
                        #if DEBUG
                        // Expiry drops the fetch (its queries are stopped), so it surfaces here as a cancellation.
                        let expired = error is CancellationError || (error as? HealthKitManager.FetchError) == .abandoned
                        let discarded = (error as? HealthKitManager.FetchError) == .supersededByFullFetch
                        await logDuration(discarded ? "discarded" : (expired ? "expired" : "error"),
                                          scope: HealthKitManager.shared.lastStartedScope?.label, error: error)
                        #endif
                        print("⚠️ Background HealthKit fetch failed: \(error)")
                    }
                    await BackgroundWork.shared.end(backgroundID)
                }
            }

            store.execute(query)
        }
    }
}
