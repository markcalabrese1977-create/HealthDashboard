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
        setupHealthKitBackgroundDelivery()
        _ = WatchSessionManager.shared   // activate WCSession early so it's ready by the first backfill
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(sharedModelContainer)
    }

    private func setupHealthKitBackgroundDelivery() {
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
                    return
                }
                gate.armTimeout(seconds: ObserverTuning.completionTimeoutSeconds)

                Task.detached(priority: .utility) {
                    defer { gate.complete(.work) }

                    // Locked device: protected health data is inaccessible and a fetch could only hang.
                    let startState = await AppStateSnapshot.current()
                    #if DEBUG
                    // Duration of the observer-path fetch, logged like the UI path (no timeout here).
                    let clock = ContinuousClock()
                    let started = clock.now
                    var joined = false
                    func logDuration(_ outcome: String) async {
                        let endState = await AppStateSnapshot.current()
                        await RefreshDurationLog.record(RefreshDurationEntry(
                            date: Date(),
                            ms: RefreshDurationLog.milliseconds(started.duration(to: clock.now)),
                            outcome: outcome, source: RefreshSource.observer.rawValue, joined: joined,
                            appStateStart: startState.appState, appStateEnd: endState.appState,
                            protectedDataAtStart: startState.protectedDataAvailable,
                            protectedDataAtEnd: endState.protectedDataAvailable))
                    }
                    #endif
                    guard startState.protectedDataAvailable else {
                        #if DEBUG
                        await logDuration(RefreshDurationLog.protectedDataUnavailableOutcome)
                        #endif
                        gate.complete(.earlyExit)
                        return
                    }

                    // Hold a background task assertion around the fetch and the saves.
                    let backgroundID = await BackgroundWork.shared.begin(name: "observer-fetch") {
                        HealthKitManager.shared.abandonInFlightLast28DaysFetch()
                    }

                    func work() async {
                    do {
                        try await HealthKitManager.shared.requestAuthorization()
                        let points: [DailyHealthPoint]
                        #if DEBUG
                        do {
                            points = try await HealthKitManager.shared.fetchLast28Days(didJoinExisting: { joined = $0 })
                            await logDuration("success")
                        } catch {
                            await logDuration("error")
                            throw error
                        }
                        #else
                        points = try await HealthKitManager.shared.fetchLast28Days()
                        #endif

                        guard let last = points.last else { return }

                        var snap = await SharedStore.load()
                        let cal = Calendar.current
                        let snapIsToday = cal.isDateInToday(snap.updatedAt)
                        let fetchedHRV = last.hrvMS.map { Int($0.rounded()) }
                        let hrvMismatch = fetchedHRV != nil && fetchedHRV != snap.hrv

                        // On a new day, zero load values before writing fresh ones
                                                if !snapIsToday {
                                                    snap.stepsToday = 0
                                                    snap.activeEnergyTodayKcal = 0
                                                    snap.exerciseMinutesToday = 0
                                                    snap.standHoursToday = 0
                                                    snap.workoutCountToday = 0
                                                }

                                                // RHR is always live
                                                if let rhr = last.restingHR { snap.restingHR = Int(rhr.rounded()) }

                        // HRV: lock once written today, allow correction if value changed
                        if !snapIsToday || hrvMismatch {
                            if let hrv = last.hrvMS { snap.hrv = Int(hrv.rounded()) }
                        }

                        // Sleep: always write on a new day — independent of HRV
                        let fetchedSleep = last.sleepHours
                        let sleepMismatch: Bool = {
                            guard let fetched = fetchedSleep else { return false }
                            return abs(fetched - snap.sleepHours) > (5.0 / 60.0)
                        }()
                        if !snapIsToday || sleepMismatch {
                            if let sleep = last.sleepHours { snap.sleepHours = sleep }
                            if let inBed = last.sleepInBedHours { snap.sleepInBedHours = inBed }
                        }

                        if let steps = last.steps { snap.stepsToday = Int(steps.rounded()) }
                        if let kcal = last.activeEnergyKcal { snap.activeEnergyTodayKcal = Int(kcal.rounded()) }
                        if let ex = last.exerciseMinutes { snap.exerciseMinutesToday = Int(ex.rounded()) }
                        if let st = last.standHours { snap.standHoursToday = st }
                        if let wc = last.workoutCount { snap.workoutCountToday = Int(wc.rounded()) }
                        snap.updatedAt = Date()

                        await SharedStore.save(snap)
                        await SharedStore.saveHistory(points)

                        // This path has no @State readiness to reuse (headless background
                        // delivery, no ContentView on screen) — evaluate here so the widget
                        // projection stays current even when the app is never foregrounded.
                        // Safe to run from the main app process (this is a Task.detached off
                        // the app's own HKObserverQuery, not an extension) — see the
                        // main-app-only guard on appendVerdictLog.
                        let manual = await SharedStore.loadManual()
                        let evaluated = ReadinessEngine.evaluate(history: points, manual: manual)
                        await SharedStore.saveWidgetProjection(
                            WidgetProjection(
                                truth: evaluated.truth,
                                flagCount: evaluated.flags.count,
                                rhr: snap.restingHR,
                                hrv: snap.hrv,
                                sleepHours: snap.sleepHours,
                                rhrSeries: points.suffix(28).map { $0.restingHR },
                                hrvSeries: points.suffix(28).map { $0.hrvMS },
                                sleepSeries: points.suffix(28).map { $0.sleepHours },
                                updatedAt: snap.updatedAt
                            )
                        )

                        WidgetCenter.shared.reloadTimelines(ofKind: "HealthDashboardWidget")

                    } catch {
                        print("⚠️ Background HealthKit fetch failed: \(error)")
                    }
                    }
                    await work()
                    await BackgroundWork.shared.end(backgroundID)
                }
            }

            store.execute(query)
        }
    }
}
