import Foundation
import HealthKit

// S2 (display and storage only; nothing here is read by ReadinessEngine). Per-workout Apple Effort, cached by
// workout UUID in the same shape as WorkoutHRCache (branch workout-hr-cache): same key style, a `version`
// field, entries keyed by uuid, a start/end/duration fingerprint. Types are named Effort* so the two files
// can merge without a symbol clash.
//
// Everything here is pure; the HealthKit query is injected.

/// The identity and timing of one workout, as the fetch sees it.
nonisolated struct EffortWorkoutRef: Equatable, Sendable {
    var uuid: String
    var dayISO: String
    var start: Date
    var end: Date
    var duration: TimeInterval
    var activity: String
}

nonisolated enum EffortSource: String, Codable, Equatable, Sendable {
    case user, estimate, none
}

/// One related effort sample, already split by HealthKit type.
nonisolated struct EffortSample: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case userEntered, estimated }
    var kind: Kind
    var value: Double
    var date: Date
}

nonisolated struct EffortChoice: Equatable, Sendable {
    var effort: Double?
    var effortSource: EffortSource
    var estimatedEffort: Double?
}

nonisolated enum WorkoutEffort {
    /// User-entered first, else the estimate. When both exist the estimate is kept as well. Within a kind the
    /// latest sample wins.
    static func choose(_ samples: [EffortSample]) -> EffortChoice {
        func latest(_ k: EffortSample.Kind) -> Double? {
            samples.filter { $0.kind == k }.max(by: { $0.date < $1.date })?.value
        }
        let user = latest(.userEntered), est = latest(.estimated)
        if let user { return EffortChoice(effort: user, effortSource: .user, estimatedEffort: est) }
        if let est { return EffortChoice(effort: est, effortSource: .estimate, estimatedEffort: est) }
        return EffortChoice(effort: nil, effortSource: .none, estimatedEffort: nil)
    }
}

nonisolated struct CachedWorkoutEffort: Codable, Equatable, Sendable {
    var dayISO: String
    var activity: String
    var start: Date
    var end: Date
    var duration: TimeInterval
    var effort: Double?
    var effortSource: EffortSource
    var estimatedEffort: Double?

    func matches(_ w: EffortWorkoutRef) -> Bool {
        start == w.start && end == w.end && duration == w.duration
    }
}

nonisolated struct WorkoutEffortCacheData: Codable, Equatable, Sendable {
    var version: Int = WorkoutEffortCache.version
    var entries: [String: CachedWorkoutEffort] = [:]
}

nonisolated enum WorkoutEffortCache {
    static let version = 1
    static let key = "workoutEffort.cache.v1"
    /// A workout with no user-entered score is re-queried until it ended this long ago (Apple's estimate can
    /// arrive after the workout, and a score can be added later).
    static let effortSettleSeconds: TimeInterval = 48 * 3600

    private static var shared: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }

    static func load(defaults: UserDefaults? = nil) -> WorkoutEffortCacheData {
        guard let data = (defaults ?? shared)?.data(forKey: key),
              let decoded = try? JSONDecoder().decode(WorkoutEffortCacheData.self, from: data),
              decoded.version == version else { return WorkoutEffortCacheData() }
        return decoded
    }

    static func save(_ cache: WorkoutEffortCacheData, defaults: UserDefaults? = nil) {
        if let data = try? JSONEncoder().encode(cache) { (defaults ?? shared)?.set(data, forKey: key) }
    }

    enum Mode: Equatable, Sendable {
        /// Foreground and user-tap refreshes.
        case query
        /// Background observer runs: read the cache, issue no HealthKit query, change nothing.
        case cacheOnly
    }

    /// True when the cached entry needs no further query.
    static func isFinal(_ e: CachedWorkoutEffort, now: Date) -> Bool {
        e.effortSource == .user || now.timeIntervalSince(e.end) > effortSettleSeconds
    }

    struct Resolution: Equatable, Sendable {
        var cache: WorkoutEffortCacheData
        /// How many workouts were queried (the effort relationship queries issued).
        var queried: Int
    }

    /// `fetch` returns the related samples, or nil when the query failed (the old entry is then kept).
    static func resolve(
        workouts: [EffortWorkoutRef], mode: Mode, cache: WorkoutEffortCacheData, now: Date,
        fetch: @escaping @Sendable (EffortWorkoutRef) async -> [EffortSample]?
    ) async -> Resolution {
        guard mode == .query else { return Resolution(cache: cache, queried: 0) }

        var toQuery: [EffortWorkoutRef] = []
        for w in workouts {
            if let hit = cache.entries[w.uuid], hit.matches(w), isFinal(hit, now: now) { continue }
            toQuery.append(w)
        }

        var fetched: [String: [EffortSample]] = [:]
        await withTaskGroup(of: (String, [EffortSample]?).self) { group in
            for w in toQuery { group.addTask { (w.uuid, await fetch(w)) } }
            for await (uuid, samples) in group { if let samples { fetched[uuid] = samples } }
        }

        var next = cache
        next.version = version
        for w in toQuery {
            guard let samples = fetched[w.uuid] else { continue }   // failed query: keep what we had
            let c = WorkoutEffort.choose(samples)
            next.entries[w.uuid] = CachedWorkoutEffort(
                dayISO: w.dayISO, activity: w.activity, start: w.start, end: w.end, duration: w.duration,
                effort: c.effort, effortSource: c.effortSource, estimatedEffort: c.estimatedEffort)
        }
        let inWindow = Set(workouts.map(\.uuid))
        next.entries = next.entries.filter { inWindow.contains($0.key) }
        return Resolution(cache: next, queried: toQuery.count)
    }
}

/// Day load against the median of the prior days that had load.
nonisolated enum DayLoadContext {
    struct Result: Equatable, Sendable {
        var load: Double?
        var priorMedian: Double?
        var priorCount: Int
    }

    static func compute(dayISO: String, loads: [String: Double]) -> Result {
        let own = loads[dayISO].flatMap { $0 > 0 ? $0 : nil }
        // ISO day strings sort chronologically.
        let prior = loads.filter { $0.key < dayISO && $0.value > 0 }.map(\.value).sorted()
        var median: Double?
        if !prior.isEmpty {
            let m = prior.count / 2
            median = prior.count % 2 == 1 ? prior[m] : (prior[m - 1] + prior[m]) / 2
        }
        return Result(load: own, priorMedian: median, priorCount: prior.count)
    }
}

/// The per-day text of the self-report dump. No derived quality score.
nonisolated enum WorkoutEffortDump {
    static func line(dayISO: String, workouts: [CachedWorkoutEffort], load: DayLoadContext.Result) -> String {
        "  \(dayISO) | \(text(workouts: workouts, load: load))"
    }

    /// F-57: the name to show for a stored activity. Entries cached before a type got its name store the
    /// "Activity <raw value>" fallback and, once final, are never re-fetched; this maps such a fallback through
    /// the current HealthKitManager.activityName. The stored value is left as it is.
    static func displayName(_ stored: String) -> String {
        let prefix = "Activity "
        guard stored.hasPrefix(prefix), let raw = UInt(stored.dropFirst(prefix.count)),
              let type = HKWorkoutActivityType(rawValue: raw) else { return stored }
        return HealthKitManager.activityName(type)
    }

    /// The workouts-and-load part, without the day, for the self-report dump's per-day line.
    static func text(workouts: [CachedWorkoutEffort], load: DayLoadContext.Result) -> String {
        func num(_ v: Double?) -> String { v.map { String(format: "%g", ($0 * 10).rounded() / 10) } ?? "—" }
        let loadText = "load=\(num(load.load)) median=\(num(load.priorMedian)) n=\(load.priorCount)"
        guard !workouts.isEmpty else { return "no workouts | \(loadText)" }
        let parts = workouts.sorted { $0.start < $1.start }.map { w -> String in
            let effort = w.effort.map { "effort=\(num($0))" } ?? "effort=no score found"
            var t = "\(displayName(w.activity)) \(Int((w.duration / 60).rounded()))min \(effort) source=\(w.effortSource.rawValue)"
            if let e = w.estimatedEffort, w.effortSource == .user { t += " estimate=\(num(e))" }
            return t
        }
        return "\(parts.joined(separator: "; ")) | \(loadText)"
    }
}
