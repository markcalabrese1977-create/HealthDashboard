import XCTest
import HealthKit
@testable import HealthDashboard

/// S2: effort sample selection, the settle/re-query rule, pruning, background cache-only reads, the dump line,
/// and day load against the median of prior days that had load. The HealthKit query is injected.
final class WorkoutEffortCacheTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3600

    private func ref(_ id: String, endedHoursAgo: Double, day: String = "2026-12-05", minutes: Double = 53) -> EffortWorkoutRef {
        let end = now.addingTimeInterval(-endedHoursAgo * hour)
        return EffortWorkoutRef(uuid: id, dayISO: day, start: end.addingTimeInterval(-minutes * 60), end: end,
                                duration: minutes * 60, activity: "Traditional Strength Training")
    }

    private func s(_ k: EffortSample.Kind, _ v: Double, ageHours: Double = 0) -> EffortSample {
        EffortSample(kind: k, value: v, date: now.addingTimeInterval(-ageHours * hour))
    }

    private func entry(_ w: EffortWorkoutRef, effort: Double?, source: EffortSource, estimate: Double? = nil) -> CachedWorkoutEffort {
        CachedWorkoutEffort(dayISO: w.dayISO, activity: w.activity, start: w.start, end: w.end, duration: w.duration,
                            effort: effort, effortSource: source, estimatedEffort: estimate)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private(set) var calls: [String] = []
        func hit(_ id: String) { lock.lock(); calls.append(id); lock.unlock() }
    }

    // MARK: selection

    func testUserEnteredWinsAndEstimateIsKeptAlongside() {
        let c = WorkoutEffort.choose([s(.estimated, 5), s(.userEntered, 6)])
        XCTAssertEqual(c, EffortChoice(effort: 6, effortSource: .user, estimatedEffort: 5))
    }

    func testEstimateOnlyFallsBackWithSourceEstimate() {
        let c = WorkoutEffort.choose([s(.estimated, 4.5)])
        XCTAssertEqual(c, EffortChoice(effort: 4.5, effortSource: .estimate, estimatedEffort: 4.5))
    }

    func testNoSamplesIsNilEffortSourceNone() {
        XCTAssertEqual(WorkoutEffort.choose([]), EffortChoice(effort: nil, effortSource: .none, estimatedEffort: nil))
    }

    func testLatestSampleWithinAKindWins() {
        let c = WorkoutEffort.choose([s(.userEntered, 3, ageHours: 5), s(.userEntered, 7, ageHours: 1)])
        XCTAssertEqual(c.effort, 7)
    }

    // MARK: settle / re-query

    func testUserEnteredEntryIsFinalAtAnyAge() {
        let w = ref("A", endedHoursAgo: 1)
        XCTAssertTrue(WorkoutEffortCache.isFinal(entry(w, effort: 6, source: .user), now: now))
    }

    func testEstimateOnlyAndNoScoreAreNotFinalInside48h() {
        let w = ref("A", endedHoursAgo: 47.9)
        XCTAssertFalse(WorkoutEffortCache.isFinal(entry(w, effort: 5, source: .estimate, estimate: 5), now: now))
        XCTAssertFalse(WorkoutEffortCache.isFinal(entry(w, effort: nil, source: .none), now: now))
    }

    func testEstimateOnlyAndNoScoreAreFinalOutside48h() {
        let w = ref("A", endedHoursAgo: 48.1)
        XCTAssertTrue(WorkoutEffortCache.isFinal(entry(w, effort: 5, source: .estimate, estimate: 5), now: now))
        XCTAssertTrue(WorkoutEffortCache.isFinal(entry(w, effort: nil, source: .none), now: now))
    }

    func testEffortSettleConstantIs48Hours() {
        XCTAssertEqual(WorkoutEffortCache.effortSettleSeconds, 48 * 3600)
    }

    func testResolveQueriesOnlyWorkoutsWithoutAFinalEntry() async {
        let done = ref("done", endedHoursAgo: 100), recent = ref("recent", endedHoursAgo: 10), fresh = ref("new", endedHoursAgo: 200)
        var cache = WorkoutEffortCacheData()
        cache.entries["done"] = entry(done, effort: 6, source: .user)
        cache.entries["recent"] = entry(recent, effort: 4, source: .estimate, estimate: 4)
        let counter = Counter()
        let r = await WorkoutEffortCache.resolve(workouts: [done, recent, fresh], mode: .query, cache: cache, now: now) { w in
            counter.hit(w.uuid); return [EffortSample(kind: .userEntered, value: 7, date: self.now)]
        }
        XCTAssertEqual(Set(counter.calls), ["recent", "new"])
        XCTAssertEqual(r.queried, 2)
        XCTAssertEqual(r.cache.entries["done"]?.effort, 6, "a final user-entered entry is not overwritten")
        XCTAssertEqual(r.cache.entries["recent"]?.effort, 7)
        XCTAssertEqual(r.cache.entries["recent"]?.effortSource, .user)
        XCTAssertEqual(r.cache.entries["new"]?.effort, 7)
    }

    func testBackfillQueriesTheWholeWindowOnAnEmptyCache() async {
        let ws = (0..<5).map { ref("W\($0)", endedHoursAgo: 100 + Double($0)) }
        let counter = Counter()
        let r = await WorkoutEffortCache.resolve(workouts: ws, mode: .query, cache: WorkoutEffortCacheData(), now: now) { w in
            counter.hit(w.uuid); return []
        }
        XCTAssertEqual(r.queried, 5)
        XCTAssertEqual(r.cache.entries.count, 5)
        XCTAssertEqual(r.cache.entries["W0"]?.effortSource, EffortSource.none)
        XCTAssertNil(r.cache.entries["W0"]?.effort)
    }

    func testFinalEntriesAreNotRequeriedOnTheNextRun() async {
        let ws = [ref("A", endedHoursAgo: 100), ref("B", endedHoursAgo: 200)]
        let first = await WorkoutEffortCache.resolve(workouts: ws, mode: .query, cache: WorkoutEffortCacheData(), now: now) { _ in
            [EffortSample(kind: .estimated, value: 5, date: self.now)]
        }
        XCTAssertEqual(first.queried, 2)
        XCTAssertEqual(first.cache.entries.count, 2)
        let counter = Counter()
        let second = await WorkoutEffortCache.resolve(workouts: ws, mode: .query, cache: first.cache, now: now) { w in counter.hit(w.uuid); return [] }
        XCTAssertEqual(second.queried, 0)
        XCTAssertEqual(counter.calls, [])
        XCTAssertEqual(second.cache, first.cache)
    }

    func testChangedFingerprintIsRequeried() async {
        let w = ref("A", endedHoursAgo: 100)
        var cache = WorkoutEffortCacheData()
        var e = entry(w, effort: 6, source: .user); e.duration += 600
        cache.entries["A"] = e
        let r = await WorkoutEffortCache.resolve(workouts: [w], mode: .query, cache: cache, now: now) { _ in
            [EffortSample(kind: .userEntered, value: 8, date: self.now)]
        }
        XCTAssertEqual(r.queried, 1)
        XCTAssertEqual(r.cache.entries["A"]?.effort, 8)
    }

    func testFailedQueryKeepsTheOldEntry() async {
        let w = ref("A", endedHoursAgo: 10)
        var cache = WorkoutEffortCacheData()
        cache.entries["A"] = entry(w, effort: 4, source: .estimate, estimate: 4)
        let r = await WorkoutEffortCache.resolve(workouts: [w], mode: .query, cache: cache, now: now) { _ in nil }
        XCTAssertEqual(r.queried, 1)
        XCTAssertEqual(r.cache.entries["A"]?.effort, 4)
    }

    // MARK: pruning

    func testEntriesOutsideTheWindowArePruned() async {
        let inWin = ref("in", endedHoursAgo: 100), gone = ref("gone", endedHoursAgo: 900)
        var cache = WorkoutEffortCacheData()
        cache.entries["in"] = entry(inWin, effort: 6, source: .user)
        cache.entries["gone"] = entry(gone, effort: 6, source: .user)
        let r = await WorkoutEffortCache.resolve(workouts: [inWin], mode: .query, cache: cache, now: now) { _ in [] }
        XCTAssertEqual(Set(r.cache.entries.keys), ["in"])
    }

    // MARK: background runs

    func testCacheOnlyModeIssuesNoQueryAndChangesNothing() async {
        let cached = ref("c", endedHoursAgo: 10), uncached = ref("u", endedHoursAgo: 300)
        var cache = WorkoutEffortCacheData()
        cache.entries["c"] = entry(cached, effort: 4, source: .estimate, estimate: 4)
        cache.entries["old"] = entry(ref("old", endedHoursAgo: 900), effort: 5, source: .user)
        let counter = Counter()
        let r = await WorkoutEffortCache.resolve(workouts: [cached, uncached], mode: .cacheOnly, cache: cache, now: now) { w in
            counter.hit(w.uuid); return []
        }
        XCTAssertEqual(counter.calls, [])
        XCTAssertEqual(r.queried, 0)
        XCTAssertEqual(r.cache, cache, "no query, no prune, no new entry")
    }

    func testBackgroundFetchPlansNeverQueryEffort() {
        XCTAssertFalse(HealthKitManager.effortQueriesAllowed(background: true))
        XCTAssertTrue(HealthKitManager.effortQueriesAllowed(background: false))
    }

    @MainActor
    func testTheFetchPlanCarriesTheBackgroundRuleEvenWithAScopeSeam() {
        let m = HealthKitManager.shared
        let saved = m.fetchPlanProvider
        defer { m.fetchPlanProvider = saved }
        m.fetchPlanProvider = { _ in .full }
        XCTAssertFalse(m.fetchPlan(background: true).queryEffort)
        XCTAssertTrue(m.fetchPlan(background: false).queryEffort)
    }

    func testCacheRoundTripsAndAnotherVersionIsDiscarded() throws {
        let suite = UserDefaults(suiteName: "s2.test.\(UUID().uuidString)")!
        let w = ref("A", endedHoursAgo: 10)
        var data = WorkoutEffortCacheData(); data.entries["A"] = entry(w, effort: 6, source: .user, estimate: 5)
        WorkoutEffortCache.save(data, defaults: suite)
        XCTAssertEqual(WorkoutEffortCache.load(defaults: suite), data)
        var other = data; other.version = 99
        WorkoutEffortCache.save(other, defaults: suite)
        XCTAssertEqual(WorkoutEffortCache.load(defaults: suite), WorkoutEffortCacheData())
        XCTAssertEqual(WorkoutEffortCache.key, "workoutEffort.cache.v1")
    }

    // MARK: day load against the median of prior days that had load

    func testLoadAgainstMedianOfPriorDaysWithLoad() {
        let loads = ["2026-12-01": 100.0, "2026-12-02": 0, "2026-12-03": 300.0, "2026-12-04": 200.0, "2026-12-05": 250.0, "2026-12-06": 999.0]
        let r = DayLoadContext.compute(dayISO: "2026-12-05", loads: loads)
        XCTAssertEqual(r.load, 250)
        XCTAssertEqual(r.priorCount, 3, "the zero day and later days are excluded")
        XCTAssertEqual(r.priorMedian, 200)
    }

    func testMedianOfAnEvenCountIsTheMeanOfTheMiddleTwo() {
        let r = DayLoadContext.compute(dayISO: "2026-12-05", loads: ["2026-12-01": 100, "2026-12-02": 200, "2026-12-03": 300, "2026-12-04": 400, "2026-12-05": 50])
        XCTAssertEqual(r.priorMedian, 250)
    }

    func testNoPriorLoadHasNoMedianAndNoLoadDayHasNilLoad() {
        XCTAssertNil(DayLoadContext.compute(dayISO: "2026-12-01", loads: ["2026-12-01": 80]).priorMedian)
        let none = DayLoadContext.compute(dayISO: "2026-12-05", loads: ["2026-12-01": 80, "2026-12-05": 0])
        XCTAssertNil(none.load)
        XCTAssertEqual(none.priorMedian, 80)
    }

    // MARK: dump line

    func testDumpLineShowsTypeEffortSourceLoadAndMedian() {
        let w = ref("A", endedHoursAgo: 10)
        let line = WorkoutEffortDump.line(dayISO: "2026-12-05", workouts: [entry(w, effort: 6, source: .user)],
                                          load: DayLoadContext.Result(load: 250, priorMedian: 200, priorCount: 3))
        XCTAssertTrue(line.contains("2026-12-05"), line)
        XCTAssertTrue(line.contains("Traditional Strength Training"), line)
        XCTAssertTrue(line.contains("effort=6"), line)
        XCTAssertTrue(line.contains("source=user"), line)
        XCTAssertTrue(line.contains("load=250"), line)
        XCTAssertTrue(line.contains("median=200"), line)
        XCTAssertTrue(line.contains("n=3"), line)
    }

    func testDumpLineSaysNoScoreFoundWhenNothingReturned() {
        let w = ref("A", endedHoursAgo: 10)
        let line = WorkoutEffortDump.line(dayISO: "2026-12-05", workouts: [entry(w, effort: nil, source: .none)],
                                          load: DayLoadContext.Result(load: nil, priorMedian: nil, priorCount: 0))
        XCTAssertTrue(line.contains("no score found"), line)
        XCTAssertTrue(line.contains("source=none"), line)
        XCTAssertTrue(line.contains("load=—"), line)
    }

    func testDumpLineShowsBothScoresWhenBothExist() {
        let w = ref("A", endedHoursAgo: 10)
        let line = WorkoutEffortDump.line(dayISO: "2026-12-05", workouts: [entry(w, effort: 6, source: .user, estimate: 5)],
                                          load: DayLoadContext.Result(load: 10, priorMedian: nil, priorCount: 0))
        XCTAssertTrue(line.contains("estimate=5"), line)
        XCTAssertTrue(line.contains("median=—"), line)
    }

    func testDumpLineForADayWithLoadAndNoWorkoutSaysSo() {
        let line = WorkoutEffortDump.line(dayISO: "2026-12-04", workouts: [], load: DayLoadContext.Result(load: 90, priorMedian: 100, priorCount: 2))
        XCTAssertTrue(line.contains("no workouts"), line)
        XCTAssertTrue(line.contains("load=90"), line)
    }

    func testSelfReportDumpLineNoLongerPrintsTheSessionRating() {
        var r = DailySelfReport(); r.morningReadiness = "ready"; r.sessionRating = "strong"
        let line = SelfReportReveal.dumpLine(dateISO: "2026-12-07", report: r, log: [], sessions: "SESSIONS-TEXT")
        XCTAssertFalse(line.contains("session=strong"), line)
        XCTAssertTrue(line.contains("SESSIONS-TEXT"), line)
    }

    // MARK: workout type names (self-report dump)

    func testActivityNames() {
        XCTAssertEqual(HKWorkoutActivityType.mindAndBody.rawValue, 29)
        XCTAssertEqual(HealthKitManager.activityName(HKWorkoutActivityType(rawValue: 29)!), "Mind & Body")   // owner confirmed
        XCTAssertEqual(HealthKitManager.activityName(.traditionalStrengthTraining), "Traditional Strength Training")
        XCTAssertEqual(HealthKitManager.activityName(.functionalStrengthTraining), "Functional Strength Training")
        XCTAssertEqual(HealthKitManager.activityName(.yoga), "Yoga")
        XCTAssertEqual(HealthKitManager.activityName(.highIntensityIntervalTraining), "HIIT")
        XCTAssertEqual(HealthKitManager.activityName(.archery), "Activity \(HKWorkoutActivityType.archery.rawValue)")
    }

    /// F-57: entries cached before the Mind & Body name was added still store "Activity 29" (a final entry is
    /// never re-fetched). The dump shows the current name; an unknown type keeps its "Activity N" fallback.
    func testOldCachedActivityNamesDisplayWithTheCurrentName() {
        func cached(_ activity: String, minute: Int) -> CachedWorkoutEffort {
            let start = Date(timeIntervalSince1970: 1_800_000_000 + Double(minute) * 60)
            return CachedWorkoutEffort(dayISO: "2026-12-07", activity: activity, start: start, end: start + 1200,
                                       duration: 1200, effort: 3, effortSource: .user, estimatedEffort: nil)
        }
        let load = DayLoadContext.compute(dayISO: "2026-12-07", loads: [:])
        let text = WorkoutEffortDump.text(workouts: [cached("Activity 29", minute: 0)], load: load)
        XCTAssertTrue(text.contains("Mind & Body 20min"), text)
        XCTAssertFalse(text.contains("Activity 29"), text)
        let unknown = "Activity \(HKWorkoutActivityType.archery.rawValue)"
        XCTAssertTrue(WorkoutEffortDump.text(workouts: [cached(unknown, minute: 0)], load: load).contains(unknown))
        XCTAssertTrue(WorkoutEffortDump.text(workouts: [cached("Yoga", minute: 0)], load: load).contains("Yoga 20min"))
    }
}
