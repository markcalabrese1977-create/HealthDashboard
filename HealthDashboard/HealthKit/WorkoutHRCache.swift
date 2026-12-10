import Foundation

// App-target only. Per-workout average heart rate, cached by workout UUID so a narrow background fetch only
// queries HealthKit for workouts from the last few days instead of every workout in the 28-day window.
// Everything here is pure (the HealthKit query is injected) so it can be tested on fixtures.
//
// What is cached, and what is not:
//   - Only `avgHR` (the unweighted mean of the workout's HR samples) plus the workout's start, end and duration
//     as a fingerprint. TRIMP is NOT cached: it also depends on that day's resting HR and the pinned max HR,
//     so it is recomputed from the cached avgHR on every fetch (see `DailyTrimp`). Peak HR is not cached (it
//     only feeds a DEBUG print).
//   - Only workouts that ended more than `settleSeconds` ago. Watch HR samples can sync late, so a recent
//     workout's mean can still change; it is always re-queried.
//   - Never a nil or empty result: a workout with no HR samples (yet) is queried again next time.
//   - A full fetch re-queries everything (so a late revision is picked up within the 24 h a narrow fetch is
//     allowed to lean on it) and is the only one that prunes entries whose workout left the window.

/// The identity and timing of one workout, as the fetch sees it.
nonisolated struct WorkoutRef: Equatable, Sendable {
    var uuid: String
    var dayISO: String
    var start: Date
    var end: Date
    var duration: TimeInterval
}

nonisolated struct CachedWorkoutHR: Codable, Equatable, Sendable {
    var avgHR: Double
    var start: Date
    var end: Date
    var duration: TimeInterval

    func matches(_ w: WorkoutRef) -> Bool {
        start == w.start && end == w.end && duration == w.duration
    }
}

nonisolated struct WorkoutHRCacheData: Codable, Equatable, Sendable {
    var version: Int = WorkoutHRCache.version
    var entries: [String: CachedWorkoutHR] = [:]
}

nonisolated enum WorkoutHRCache {
    /// Bump when how `avgHR` is computed changes; a stored cache with another version is discarded.
    static let version = 1
    static let key = "workoutHR.cache.v1"
    /// A workout is cacheable only once it ended this long ago.
    static let settleSeconds: TimeInterval = 3 * 24 * 3600

    private static var shared: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }

    static func load(defaults: UserDefaults? = nil) -> WorkoutHRCacheData {
        guard let data = (defaults ?? shared)?.data(forKey: key),
              let decoded = try? JSONDecoder().decode(WorkoutHRCacheData.self, from: data),
              decoded.version == version else { return WorkoutHRCacheData() }
        return decoded
    }

    static func save(_ cache: WorkoutHRCacheData, defaults: UserDefaults? = nil) {
        if let data = try? JSONEncoder().encode(cache) { (defaults ?? shared)?.set(data, forKey: key) }
    }

    static func isSettled(_ w: WorkoutRef, now: Date) -> Bool {
        now.timeIntervalSince(w.end) > settleSeconds
    }

    struct Resolution: Equatable, Sendable {
        /// uuid -> average HR, for every workout that has one (cached or freshly queried).
        var avgHR: [String: Double]
        var cache: WorkoutHRCacheData
        /// How many workouts were actually queried (the HealthKit "workoutHR" queries issued).
        var queried: Int
    }

    /// Resolves the average HR of every workout. `fetch` is the HealthKit query (nil = no usable HR).
    static func resolve(
        workouts: [WorkoutRef], scope: FetchScope, cache: WorkoutHRCacheData, now: Date,
        fetch: @escaping @Sendable (WorkoutRef) async -> Double?
    ) async -> Resolution {
        var avg: [String: Double] = [:]
        var toQuery: [WorkoutRef] = []
        for w in workouts {
            if case .narrow = scope, isSettled(w, now: now),
               let hit = cache.entries[w.uuid], hit.matches(w) {
                avg[w.uuid] = hit.avgHR
            } else {
                toQuery.append(w)
            }
        }

        var fetched: [String: Double] = [:]
        await withTaskGroup(of: (String, Double?).self) { group in
            for w in toQuery {
                group.addTask { (w.uuid, await fetch(w)) }
            }
            for await (uuid, v) in group { if let v { fetched[uuid] = v } }
        }
        for (uuid, v) in fetched { avg[uuid] = v }

        var next = cache
        next.version = version
        let inWindow = Set(workouts.map(\.uuid))
        for w in toQuery {
            if let v = fetched[w.uuid], isSettled(w, now: now) {
                next.entries[w.uuid] = CachedWorkoutHR(avgHR: v, start: w.start, end: w.end, duration: w.duration)
            } else {
                // Recent, or no usable HR: never keep (or add) an entry that could be wrong or partial.
                next.entries.removeValue(forKey: w.uuid)
            }
        }
        if case .full = scope {
            next.entries = next.entries.filter { inWindow.contains($0.key) }
        }
        return Resolution(avgHR: avg, cache: next, queried: toQuery.count)
    }
}

/// The daily TRIMP (Bannister) and mean workout HR, from per-workout average HR. This is the exact arithmetic
/// that used to be inline in `fetchLastNDays`, extracted unchanged so a cached avgHR and a fresh one give
/// bit-identical days:  TRIMP = duration_min x HRr x 0.64 x e^(1.92 x HRr),  HRr = (avgHR - restHR) / (maxHR - restHR).
nonisolated enum DailyTrimp {
    struct Day: Equatable {
        var trimp: [String: Double] = [:]
        var avgHR: [String: Double] = [:]
    }

    /// `workoutsByDay` keeps each day's workouts in fetch order (the float sum depends on it).
    static func compute(workoutsByDay: [String: [WorkoutRef]], avgHR: [String: Double],
                        restingHR: [String: Double], maxHR: Double) -> Day {
        var out = Day()
        for (dayISO, workouts) in workoutsByDay {
            let restHR = restingHR[dayISO] ?? 60.0
            var dayTrimp = 0.0
            var dayHRSum = 0.0
            var dayHRCount = 0
            for w in workouts {
                guard let hr = avgHR[w.uuid] else { continue }
                let durationMin = w.duration / 60.0
                let hrr = max(0, min(1, (hr - restHR) / (maxHR - restHR)))
                dayTrimp += durationMin * hrr * 0.64 * exp(1.92 * hrr)
                dayHRSum += hr
                dayHRCount += 1
            }
            if dayTrimp > 0 { out.trimp[dayISO] = dayTrimp }
            if dayHRCount > 0 { out.avgHR[dayISO] = dayHRSum / Double(dayHRCount) }
        }
        return out
    }
}
