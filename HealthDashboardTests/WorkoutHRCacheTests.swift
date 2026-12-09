import XCTest
@testable import HealthDashboard

/// The per-workout average-HR cache and the daily TRIMP built from it. The HealthKit query is injected, so a
/// full fetch and a narrow3 fetch backed by the cache run over the same fixture.
final class WorkoutHRCacheTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)   // fixed "today"
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private let day: TimeInterval = 24 * 3600

    private func dayISO(_ d: Date) -> String { NarrowFetchPolicy.isoDay(d, calendar: cal) }

    /// One workout per `daysAgo`, 50 min, starting at 07:00 UTC of that day (ends 07:50).
    private func workout(_ id: Int, daysAgo: Double, minutes: Double = 50) -> WorkoutRef {
        let startOfToday = cal.startOfDay(for: now)
        let start = startOfToday.addingTimeInterval(-daysAgo * day + 7 * 3600)
        return WorkoutRef(uuid: "W\(id)", dayISO: dayISO(start), start: start,
                          end: start.addingTimeInterval(minutes * 60), duration: minutes * 60)
    }

    /// 28 days, a workout every day, plus a second on every 5th day (older and recent mixed).
    private func fixture() -> [WorkoutRef] {
        var out: [WorkoutRef] = []
        var id = 0
        for back in 0..<28 {
            out.append(workout(id, daysAgo: Double(back))); id += 1
            if back % 5 == 0 { out.append(workout(id, daysAgo: Double(back), minutes: 30).withStartShift(3600)); id += 1 }
        }
        return out
    }

    private func byDay(_ ws: [WorkoutRef]) -> [String: [WorkoutRef]] { Dictionary(grouping: ws, by: \.dayISO) }

    private func rest(_ ws: [WorkoutRef]) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: Set(ws.map(\.dayISO)).enumerated().map { ($1, 52 + Double($0 % 7)) })
    }

    /// Deterministic avg HR per workout.
    private func hr(_ w: WorkoutRef) -> Double { 110 + Double(abs(w.uuid.hashValue % 40)) }

    // A provider that counts calls, and can be told to return nil.
    private final class Provider: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [String] = []
        var nilFor: Set<String> = []
        var override: [String: Double] = [:]
        let base: @Sendable (WorkoutRef) -> Double
        init(_ base: @escaping @Sendable (WorkoutRef) -> Double) { self.base = base }
        func fetch(_ w: WorkoutRef) -> Double? {
            lock.lock(); defer { lock.unlock() }
            calls.append(w.uuid)
            if nilFor.contains(w.uuid) { return nil }
            return override[w.uuid] ?? base(w)
        }
    }

    private func resolve(_ ws: [WorkoutRef], _ scope: FetchScope, _ cache: WorkoutHRCacheData,
                         _ p: Provider) async -> WorkoutHRCache.Resolution {
        await WorkoutHRCache.resolve(workouts: ws, scope: scope, cache: cache, now: now) { p.fetch($0) }
    }

    // MARK: Equivalence

    func testNarrow3WithCacheEqualsFullFetchForEveryDayOlderThanThreeDays() async {
        let ws = fixture()
        let rhr = rest(ws)
        let provider = Provider { [self] in hr($0) }

        // The full fetch (also fills the cache).
        let full = await resolve(ws, .full, WorkoutHRCacheData(), provider)
        let fullDays = DailyTrimp.compute(workoutsByDay: byDay(ws), avgHR: full.avgHR, restingHR: rhr, maxHR: 170)

        // A later narrow3 fetch, same data, backed by that cache.
        let narrowProvider = Provider { [self] in hr($0) }
        let narrow = await resolve(ws, .narrow(nights: 3), full.cache, narrowProvider)
        let narrowDays = DailyTrimp.compute(workoutsByDay: byDay(ws), avgHR: narrow.avgHR, restingHR: rhr, maxHR: 170)

        let cutoff = dayISO(now.addingTimeInterval(-4 * day))
        let older = fullDays.trimp.keys.filter { $0 <= cutoff }
        XCTAssertGreaterThan(older.count, 15, "the fixture covers many days older than 3 days")
        for d in older {
            XCTAssertEqual(narrowDays.trimp[d], fullDays.trimp[d], "TRIMP, \(d)")
            XCTAssertEqual(narrowDays.avgHR[d], fullDays.avgHR[d], "workout avg HR, \(d)")
        }
        XCTAssertEqual(narrowDays, fullDays, "recent days too: the provider is unchanged")
        XCTAssertLessThan(narrow.queried, ws.count / 2, "and it queried far fewer workouts")
    }

    /// The pre-cache arithmetic, copied verbatim from the inline loop in fetchLastNDays (device-test before the
    /// cache): every workout's avgHR comes straight from the query, nothing is cached.
    private func uncachedReferenceTrimp(_ ws: [WorkoutRef], hrOf: (WorkoutRef) -> Double?,
                                        rest: [String: Double], maxHR: Double) -> (trimp: [String: Double], avgHR: [String: Double]) {
        var trimp: [String: Double] = [:]
        var avgHRDict: [String: Double] = [:]
        for (dayISO, workouts) in byDay(ws) {
            let restHR = rest[dayISO] ?? 60.0
            var dayTrimp = 0.0, dayHRSum = 0.0, dayHRCount = 0
            for w in workouts {
                guard let avgHR = hrOf(w) else { continue }
                let durationMin = w.duration / 60.0
                let hrr = max(0, min(1, (avgHR - restHR) / (maxHR - restHR)))
                dayTrimp += durationMin * hrr * 0.64 * exp(1.92 * hrr)
                dayHRSum += avgHR
                dayHRCount += 1
            }
            if dayTrimp > 0 { trimp[dayISO] = dayTrimp }
            if dayHRCount > 0 { avgHRDict[dayISO] = dayHRSum / Double(dayHRCount) }
        }
        return (trimp, avgHRDict)
    }

    func testDailyTrimpWithTheCacheColdAndWarmEqualsTheUncachedArithmeticExactly() async {
        let ws = fixture()
        let rhr = rest(ws)
        let reference = uncachedReferenceTrimp(ws, hrOf: { [self] in hr($0) }, rest: rhr, maxHR: 170)
        XCTAssertGreaterThan(reference.trimp.count, 20)

        // Cold: narrow scope, empty cache (everything is queried).
        let cold = await resolve(ws, .narrow(nights: 3), WorkoutHRCacheData(), Provider { [self] in hr($0) })
        let coldDays = DailyTrimp.compute(workoutsByDay: byDay(ws), avgHR: cold.avgHR, restingHR: rhr, maxHR: 170)
        XCTAssertEqual(coldDays.trimp, reference.trimp, "cold cache: TRIMP identical to the uncached arithmetic")
        XCTAssertEqual(coldDays.avgHR, reference.avgHR)

        // Warm: the cache the full fetch left behind, then a narrow fetch over it.
        let full = await resolve(ws, .full, WorkoutHRCacheData(), Provider { [self] in hr($0) })
        let warm = await resolve(ws, .narrow(nights: 3), full.cache, Provider { [self] in hr($0) })
        XCTAssertLessThan(warm.queried, ws.count, "the warm run really used the cache")
        let warmDays = DailyTrimp.compute(workoutsByDay: byDay(ws), avgHR: warm.avgHR, restingHR: rhr, maxHR: 170)
        XCTAssertEqual(warmDays.trimp, reference.trimp, "warm cache: TRIMP identical to the uncached arithmetic")
        XCTAssertEqual(warmDays.avgHR, reference.avgHR)
    }

    func testNarrowQueriesOnlyWorkoutsThatEndedWithinThreeDays() async {
        let ws = fixture()
        let full = await resolve(ws, .full, WorkoutHRCacheData(), Provider { [self] in hr($0) })
        let p = Provider { [self] in hr($0) }
        let narrow = await resolve(ws, .narrow(nights: 3), full.cache, p)
        let recent = ws.filter { !WorkoutHRCache.isSettled($0, now: now) }
        XCTAssertEqual(Set(p.calls), Set(recent.map(\.uuid)))
        XCTAssertEqual(narrow.queried, recent.count)
        XCTAssertEqual(full.queried, ws.count, "a full fetch queries every workout")
    }

    func testNarrowReusesTheCachedValueAndFullReplacesIt() async {
        let ws = fixture()
        let old = ws.first { WorkoutHRCache.isSettled($0, now: now) }!
        let p1 = Provider { [self] in hr($0) }
        let full = await resolve(ws, .full, WorkoutHRCacheData(), p1)
        let p2 = Provider { [self] in hr($0) }; p2.override[old.uuid] = 999
        let narrow = await resolve(ws, .narrow(nights: 3), full.cache, p2)
        XCTAssertEqual(narrow.avgHR[old.uuid], full.avgHR[old.uuid], "narrow does not re-query a settled workout")
        let refreshed = await resolve(ws, .full, full.cache, p2)
        XCTAssertEqual(refreshed.avgHR[old.uuid], 999, "a full fetch picks up a revision")
        XCTAssertEqual(refreshed.cache.entries[old.uuid]?.avgHR, 999)
    }

    // MARK: What is and is not cached

    func testRecentWorkoutsAreNeverCached() async {
        let ws = fixture()
        let r = await resolve(ws, .full, WorkoutHRCacheData(), Provider { [self] in hr($0) })
        for w in ws where !WorkoutHRCache.isSettled(w, now: now) {
            XCTAssertNil(r.cache.entries[w.uuid], "\(w.uuid) ended within 3 days")
        }
        XCTAssertFalse(r.cache.entries.isEmpty)
    }

    func testNoHeartRateIsNeverCachedAndIsQueriedAgain() async {
        let ws = fixture()
        let old = ws.first { WorkoutHRCache.isSettled($0, now: now) }!
        let p = Provider { [self] in hr($0) }; p.nilFor = [old.uuid]
        let first = await resolve(ws, .full, WorkoutHRCacheData(), p)
        XCTAssertNil(first.avgHR[old.uuid])
        XCTAssertNil(first.cache.entries[old.uuid], "a nil/empty result is not cached")

        let p2 = Provider { [self] in hr($0) }      // HR samples have synced since
        let second = await resolve(ws, .narrow(nights: 3), first.cache, p2)
        XCTAssertTrue(p2.calls.contains(old.uuid), "the next narrow run asks again")
        XCTAssertNotNil(second.avgHR[old.uuid])
    }

    func testAChangedFingerprintForcesARefetch() async {
        let ws = fixture()
        let full = await resolve(ws, .full, WorkoutHRCacheData(), Provider { [self] in hr($0) })
        var edited = ws
        let i = edited.firstIndex { WorkoutHRCache.isSettled($0, now: now) }!
        edited[i].duration += 600; edited[i].end = edited[i].end.addingTimeInterval(600)
        let p = Provider { [self] in hr($0) }
        _ = await resolve(edited, .narrow(nights: 3), full.cache, p)
        XCTAssertTrue(p.calls.contains(edited[i].uuid))
    }

    func testOnlyAFullFetchPrunesWorkoutsThatLeftTheWindow() async {
        let ws = fixture()
        let full = await resolve(ws, .full, WorkoutHRCacheData(), Provider { [self] in hr($0) })
        let kept = Array(ws.dropFirst(6))     // some workouts gone (deleted / aged out)
        let gone = Set(ws.map(\.uuid)).subtracting(kept.map(\.uuid))
        let narrow = await resolve(kept, .narrow(nights: 3), full.cache, Provider { [self] in hr($0) })
        XCTAssertTrue(gone.contains { narrow.cache.entries[$0] != nil }, "narrow never prunes")
        let pruned = await resolve(kept, .full, narrow.cache, Provider { [self] in hr($0) })
        XCTAssertTrue(gone.allSatisfy { pruned.cache.entries[$0] == nil }, "a full fetch prunes")
    }

    func testAnotherCacheVersionIsDiscarded() throws {
        let defaults = UserDefaults(suiteName: "test-workouthr-\(UUID().uuidString)")!
        var c = WorkoutHRCacheData()
        c.entries["W1"] = CachedWorkoutHR(avgHR: 120, start: now, end: now, duration: 60)
        WorkoutHRCache.save(c, defaults: defaults)
        XCTAssertEqual(WorkoutHRCache.load(defaults: defaults).entries.count, 1)
        c.version = WorkoutHRCache.version + 1
        WorkoutHRCache.save(c, defaults: defaults)
        XCTAssertTrue(WorkoutHRCache.load(defaults: defaults).entries.isEmpty)
    }

    // MARK: TRIMP arithmetic

    func testTrimpMatchesTheBannisterFormulaByHand() {
        let w = workout(1, daysAgo: 10, minutes: 60)
        // avgHR 140, rest 60, max 170: HRr = 80/110; TRIMP = 60 x HRr x 0.64 x e^(1.92 HRr)
        let hrr = 80.0 / 110.0
        let expected = 60 * hrr * 0.64 * exp(1.92 * hrr)
        let d = DailyTrimp.compute(workoutsByDay: [w.dayISO: [w]], avgHR: [w.uuid: 140],
                                   restingHR: [w.dayISO: 60], maxHR: 170)
        XCTAssertEqual(d.trimp[w.dayISO] ?? 0, expected, accuracy: 1e-12)
        XCTAssertEqual(d.avgHR[w.dayISO], 140)
    }

    func testRestingHRIsTheDaysAndDefaultsTo60() {
        let w = workout(1, daysAgo: 10)
        let withRest = DailyTrimp.compute(workoutsByDay: [w.dayISO: [w]], avgHR: [w.uuid: 140], restingHR: [w.dayISO: 60], maxHR: 170)
        let noRest = DailyTrimp.compute(workoutsByDay: [w.dayISO: [w]], avgHR: [w.uuid: 140], restingHR: [:], maxHR: 170)
        XCTAssertEqual(withRest, noRest)
        let other = DailyTrimp.compute(workoutsByDay: [w.dayISO: [w]], avgHR: [w.uuid: 140], restingHR: [w.dayISO: 50], maxHR: 170)
        XCTAssertNotEqual(other.trimp[w.dayISO], withRest.trimp[w.dayISO], "TRIMP depends on the day's resting HR, so it is not cached")
    }

    func testAWorkoutWithoutHRContributesNothingAndAHRlessDayHasNoEntry() {
        let a = workout(1, daysAgo: 9), b = workout(2, daysAgo: 8)
        let d = DailyTrimp.compute(workoutsByDay: [a.dayISO: [a], b.dayISO: [b]], avgHR: [a.uuid: 130],
                                   restingHR: [:], maxHR: 170)
        XCTAssertNotNil(d.trimp[a.dayISO])
        XCTAssertNil(d.trimp[b.dayISO])
        XCTAssertNil(d.avgHR[b.dayISO])
    }
}

private extension WorkoutRef {
    /// Same day, a later start (a second workout the same morning).
    func withStartShift(_ seconds: TimeInterval) -> WorkoutRef {
        var r = self
        r.start = start.addingTimeInterval(seconds); r.end = end.addingTimeInterval(seconds)
        return r
    }
}
