import XCTest
import HealthKit
@testable import HealthDashboard

// refresh-pipeline, commit C: one pipeline per fetch generation, shared by the UI and the observer.

// MARK: - SnapshotMerge

final class SnapshotMergeTests: XCTestCase {

    private let cal = Calendar.current
    private func date(_ d: Int, hour: Int = 12) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: hour))!
    }
    private func snap(updated: Date) -> SharedHealthSnapshot {
        SharedHealthSnapshot(restingHR: 60, hrv: 40, sleepHours: 7.0, sleepInBedHours: 7.5, updatedAt: updated,
                             stepsToday: 5000, activeEnergyTodayKcal: 300, exerciseMinutesToday: 20,
                             standHoursToday: 6, workoutCountToday: 1)
    }
    private func point(rhr: Double? = 62, hrv: Double? = 41, sleep: Double? = 7.5, inBed: Double? = 8.0,
                       steps: Double? = nil, kcal: Double? = nil) -> DailyHealthPoint {
        ReadinessParityTests.point(day: 1, rhr: rhr, hrv: hrv, sleep: sleep, inBed: inBed, steps: steps, activeEnergy: kcal,
                                   exercise: nil)
    }

    func testNewDayZeroesLoadThenWritesFresh() {
        let m = SnapshotMerge.merged(snap(updated: date(1)), with: point(steps: 100, kcal: nil), now: date(2), calendar: cal)
        XCTAssertEqual(m.stepsToday, 100)
        XCTAssertEqual(m.activeEnergyTodayKcal, 0, "zeroed on a new day, and the fetch had no value")
        XCTAssertEqual(m.exerciseMinutesToday, 0)
        XCTAssertEqual(m.hrv, 41, "HRV is written on a new day")
        XCTAssertEqual(m.sleepHours, 7.5)
        XCTAssertEqual(m.updatedAt, date(2))
    }

    func testSameDayKeepsLoadWhenTheFetchHasNone() {
        let m = SnapshotMerge.merged(snap(updated: date(2, hour: 6)), with: point(steps: nil), now: date(2), calendar: cal)
        XCTAssertEqual(m.stepsToday, 5000)
        XCTAssertEqual(m.activeEnergyTodayKcal, 300)
    }

    func testRhrIsAlwaysLive() {
        let m = SnapshotMerge.merged(snap(updated: date(2, hour: 6)), with: point(rhr: 66.4), now: date(2), calendar: cal)
        XCTAssertEqual(m.restingHR, 66)
    }

    func testSameDayHrvIsCorrectedOnlyWhenItChanged() {
        let changed = SnapshotMerge.merged(snap(updated: date(2, hour: 6)), with: point(hrv: 45), now: date(2), calendar: cal)
        XCTAssertEqual(changed.hrv, 45)
        let unchanged = SnapshotMerge.merged(snap(updated: date(2, hour: 6)), with: point(hrv: nil), now: date(2), calendar: cal)
        XCTAssertEqual(unchanged.hrv, 40, "a missing fetched HRV never erases the stored one")
    }

    func testSameDaySleepMovesOnlyBeyondFiveMinutes() {
        let within = SnapshotMerge.merged(snap(updated: date(2, hour: 6)), with: point(sleep: 7.0 + 4.0 / 60.0), now: date(2), calendar: cal)
        XCTAssertEqual(within.sleepHours, 7.0, accuracy: 1e-9, "4 minutes: keep the stored value")
        let beyond = SnapshotMerge.merged(snap(updated: date(2, hour: 6)), with: point(sleep: 7.0 + 6.0 / 60.0, inBed: 8.2), now: date(2), calendar: cal)
        XCTAssertEqual(beyond.sleepHours, 7.0 + 6.0 / 60.0, accuracy: 1e-9)
        XCTAssertEqual(beyond.sleepInBedHours, 8.2, accuracy: 1e-9)
    }
}

// MARK: - RefreshPipeline

@MainActor
final class RefreshPipelineTests: XCTestCase {

    private final class Recorder {
        var calls: [String] = []
        var evaluatedManual: [ManualReadinessInputs] = []
        var watchSends = 0
        var watchSucceeds = true
        var manual = ManualReadinessInputs.default
        var readinessFlags: [String] = []
        var snapshot = SharedHealthSnapshot(restingHR: 60, hrv: 40, sleepHours: 7, sleepInBedHours: 7.5, updatedAt: .distantPast,
                                            stepsToday: 0, activeEnergyTodayKcal: 0, exerciseMinutesToday: 0,
                                            standHoursToday: 0, workoutCountToday: 0)
    }

    private func makePipeline(_ r: Recorder) -> RefreshPipeline {
        RefreshPipeline(dependencies: .init(
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            loadSnapshot: { r.calls.append("loadSnapshot"); return r.snapshot },
            saveSnapshot: { r.calls.append("saveSnapshot"); r.snapshot = $0 },
            saveHistory: { _ in r.calls.append("saveHistory") },
            loadManual: { r.calls.append("loadManual"); return r.manual },
            evaluate: { _, m in
                r.calls.append("evaluate"); r.evaluatedManual.append(m)
                var res = ReadinessResult.empty
                res.flags = r.readinessFlags
                return res
            },
            attachSleepQuality: { _, _, _ in r.calls.append("sleepQuality") },
            saveProjection: { _ in r.calls.append("saveProjection") },
            sendWatch: { _ in r.calls.append("sendWatch"); r.watchSends += 1; return r.watchSucceeds },
            reloadTimelines: { r.calls.append("reloadTimelines") }
        ))
    }

    private func points(_ n: Double = 1) -> [DailyHealthPoint] { [ReadinessParityTests.point(day: 28, steps: n)] }

    func testStepsRunInOrder() {
        let r = Recorder()
        _ = makePipeline(r).ingest(points: points(), generation: 1, source: .userTap)
        XCTAssertEqual(r.calls, ["saveHistory", "loadSnapshot", "saveSnapshot", "loadManual", "evaluate",
                                 "sleepQuality", "saveProjection", "sendWatch", "reloadTimelines"])
    }

    func testJoinersOfOneFetchGenerationRunItOnce() {
        let r = Recorder()
        let p = makePipeline(r)
        let first = p.ingest(points: points(), generation: 7, source: .observer)
        let second = p.ingest(points: points(), generation: 7, source: .userTap)
        let third = p.ingest(points: points(), generation: 7, source: .observer)

        XCTAssertEqual(r.calls.filter { $0 == "evaluate" }.count, 1, "one engine run for three callers")
        XCTAssertEqual(r.calls.filter { $0 == "saveHistory" }.count, 1)
        guard case .ran(let a) = first, case .alreadyIngested(let b) = second, case .alreadyIngested(let c) = third else {
            return XCTFail("expected ran, alreadyIngested, alreadyIngested; got \(first) \(second) \(third)")
        }
        XCTAssertEqual(a, b)
        XCTAssertEqual(a, c)
    }

    func testANewGenerationRunsAgain() {
        let r = Recorder()
        let p = makePipeline(r)
        p.ingest(points: points(), generation: 1, source: .observer)
        p.ingest(points: points(2), generation: 2, source: .observer)
        XCTAssertEqual(r.calls.filter { $0 == "evaluate" }.count, 2)
    }

    func testNoGenerationAlwaysRuns() {
        let r = Recorder()
        let p = makePipeline(r)
        p.ingest(points: points(), generation: nil, source: .userTap)
        p.ingest(points: points(), generation: nil, source: .userTap)
        XCTAssertEqual(r.calls.filter { $0 == "evaluate" }.count, 2)
    }

    func testEmptyPointsWriteNothing() {
        let r = Recorder()
        XCTAssertEqual(makePipeline(r).ingest(points: [], generation: 1, source: .observer), .emptyPoints)
        XCTAssertTrue(r.calls.isEmpty, "an empty fetch must never replace a stored history")
    }

    func testWatchIsSkippedWhenTheContentIsUnchanged() {
        let r = Recorder()
        let p = makePipeline(r)
        p.ingest(points: points(1), generation: 1, source: .observer)
        p.ingest(points: points(1), generation: 2, source: .observer)      // same content, later updatedAt
        XCTAssertEqual(r.watchSends, 1, "unchanged payload: not sent again")

        p.ingest(points: points(9), generation: 3, source: .observer)      // content changed
        XCTAssertEqual(r.watchSends, 2)
    }

    func testAFailedWatchSendIsRetriedNextTime() {
        let r = Recorder()
        r.watchSucceeds = false
        let p = makePipeline(r)
        p.ingest(points: points(), generation: 1, source: .observer)
        p.ingest(points: points(), generation: 2, source: .observer)
        XCTAssertEqual(r.watchSends, 2, "not recorded as sent, so it is attempted again")
    }

    func testIngestDurationIsRecorded() {
        let r = Recorder()
        let p = makePipeline(r)
        XCTAssertNil(p.lastIngestMs)
        p.ingest(points: points(), generation: 1, source: .observer)
        XCTAssertNotNil(p.lastIngestMs)
    }
}

// MARK: - Manual input comes from the store

@MainActor
final class RefreshPipelineManualInputTests: XCTestCase {

    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedManual: Data?

    override func setUp() {
        super.setUp()
        savedManual = suite?.data(forKey: SharedStore.manualKey)
        suite?.removeObject(forKey: SharedStore.manualKey)
    }

    override func tearDown() {
        if let savedManual { suite?.set(savedManual, forKey: SharedStore.manualKey) }
        else { suite?.removeObject(forKey: SharedStore.manualKey) }
        super.tearDown()
    }

    private func pipeline(capture: @escaping (ManualReadinessInputs) -> Void) -> RefreshPipeline {
        var deps = RefreshPipeline.Dependencies.live
        deps.saveHistory = { _ in }
        deps.loadSnapshot = { SharedHealthSnapshot(restingHR: 0, hrv: 0, sleepHours: 0, sleepInBedHours: 0, updatedAt: .distantPast,
                                                   stepsToday: 0, activeEnergyTodayKcal: 0, exerciseMinutesToday: 0,
                                                   standHoursToday: 0, workoutCountToday: 0) }
        deps.saveSnapshot = { _ in }
        deps.evaluate = { _, m in capture(m); return .empty }
        deps.attachSleepQuality = { _, _, _ in }
        deps.saveProjection = { _ in }
        deps.sendWatch = { _ in false }
        deps.reloadTimelines = { }
        return RefreshPipeline(dependencies: deps)
    }

    private let points = [ReadinessParityTests.point(day: 28)]

    // The Reality-check setters call persistManual() on the same main-actor turn as the edit, and its
    // first statement is SharedStore.saveManual: a pipeline run after an edit always reads it.
    func testARealityCheckEditSavedToTheStoreIsWhatThePipelineEvaluates() {
        var seen: ManualReadinessInputs?
        SharedStore.saveManual(ManualReadinessInputs(painLevel: 6, isSick: true))      // what persistManual does
        pipeline { seen = $0 }.ingest(points: points, generation: 1, source: .observer)
        XCTAssertEqual(seen?.painLevel, 6)
        XCTAssertEqual(seen?.isSick, true)
    }

    // The behavior change the commit message calls out: a stored value from a previous day has expired.
    func testAnExpiredStoredManualEvaluatesAsDefault() {
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        SharedStore.saveManual(ManualReadinessInputs(painLevel: 6, isSick: true), now: yesterday)
        var seen: ManualReadinessInputs?
        pipeline { seen = $0 }.ingest(points: points, generation: 1, source: .userTap)
        XCTAssertEqual(seen?.painLevel, 0)
        XCTAssertEqual(seen?.isSick, false)
    }
}

// MARK: - Observer preflight

final class ObserverPreflightTests: XCTestCase {

    func testOnlyAnUnlockedDeviceWithNoPromptNeededProceeds() {
        XCTAssertEqual(ObserverPreflight.decide(protectedDataAvailable: true, requestStatus: .unnecessary), .proceed)
    }

    func testAPromptThatWouldBeNeededExitsEarly() {
        XCTAssertEqual(ObserverPreflight.decide(protectedDataAvailable: true, requestStatus: .shouldRequest), .authorizationNeeded)
    }

    func testAnUnknownOrUnreadableStatusIsTreatedAsNeedingAuthorization() {
        XCTAssertEqual(ObserverPreflight.decide(protectedDataAvailable: true, requestStatus: .unknown), .authorizationNeeded)
        XCTAssertEqual(ObserverPreflight.decide(protectedDataAvailable: true, requestStatus: nil), .authorizationNeeded)
    }

    func testALockedDeviceExitsAsProtectedDataUnavailableWhateverTheStatus() {
        for status: HKAuthorizationRequestStatus? in [.unnecessary, .shouldRequest, .unknown, nil] {
            XCTAssertEqual(ObserverPreflight.decide(protectedDataAvailable: false, requestStatus: status), .protectedDataUnavailable)
        }
    }

    func testAuthorizationNeededGetsItsOwnOutcomeAndStaysOutOfThePercentiles() {
        let entries = [
            RefreshDurationEntry(date: .distantPast, ms: 200, outcome: "success", source: "observer", joined: false),
            RefreshDurationEntry(date: .distantPast, ms: 0, outcome: ObserverPreflight.authorizationNeededOutcome, source: "observer", joined: false),
        ]
        let s = RefreshDurationLog.summary(of: entries)
        XCTAssertEqual(s.authorizationNeeded, 1)
        XCTAssertEqual(s.p50, 200)
        XCTAssertEqual(s.count, 2)
    }
}


// A fetch generation belongs to one HealthKit fetch: callers that join it share it, and the next fetch
// gets a new one. That is what makes the pipeline run once per fetch and again for the next fetch.
@MainActor
final class FetchGenerationPipelineTests: XCTestCase {

    override func tearDown() {
        HealthKitManager.shared.last28DaysFetchOperation = nil
        HealthKitManager.shared.abandonInFlightLast28DaysFetch()
        super.tearDown()
    }

    func testTwoSequentialFetchesGetNewGenerationsAndRunThePipelineTwice() async throws {
        let m = HealthKitManager.shared
        // The test host app starts its own real fetch at launch. Drop it, so the seam below is what runs
        // and this test never joins that fetch.
        m.abandonInFlightLast28DaysFetch()
        var evaluations = 0
        let pipeline = RefreshPipeline(dependencies: .init(
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            loadSnapshot: { SharedHealthSnapshot(restingHR: 60, hrv: 40, sleepHours: 7, sleepInBedHours: 7.5, updatedAt: .distantPast,
                                                 stepsToday: 0, activeEnergyTodayKcal: 0, exerciseMinutesToday: 0,
                                                 standHoursToday: 0, workoutCountToday: 0) },
            saveSnapshot: { _ in },
            saveHistory: { _ in },
            loadManual: { .default },
            evaluate: { _, _ in evaluations += 1; return .empty },
            attachSleepQuality: { _, _, _ in },
            saveProjection: { _ in },
            sendWatch: { _ in true },
            reloadTimelines: { }
        ))
        m.last28DaysFetchOperation = { [ReadinessParityTests.point(day: 28, steps: 1)] }

        let first = try await m.fetchLast28DaysWithGeneration()
        m.last28DaysFetchOperation = { [ReadinessParityTests.point(day: 28, steps: 2)] }
        let second = try await m.fetchLast28DaysWithGeneration()

        // Greater, not "+1": the host app's own observer may start a fetch in between.
        XCTAssertGreaterThan(second.generation, first.generation, "each new fetch gets a new, higher generation")

        guard case .ran = pipeline.ingest(points: first.points, generation: first.generation, source: .userTap),
              case .ran = pipeline.ingest(points: second.points, generation: second.generation, source: .observer) else {
            return XCTFail("both fetches must run the pipeline")
        }
        XCTAssertEqual(evaluations, 2, "two sequential fetches run the pipeline twice")

        // A late joiner of the second fetch's generation still runs nothing.
        guard case .alreadyIngested = pipeline.ingest(points: second.points, generation: second.generation, source: .userTap) else {
            return XCTFail("a joiner of the same generation must not re-run")
        }
        XCTAssertEqual(evaluations, 2)
    }
}
