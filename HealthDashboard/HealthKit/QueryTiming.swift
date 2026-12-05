import Foundation
import HealthKit

// App-target only. Per-query timing for BACKGROUND fetches, DEBUG only: where do the seconds go?
//
// A fetch started for a background caller (`background: true`) binds a QueryTimingRun for its whole
// duration (a task-local, so every query under it, including `async let` children, can see it).
// `cancellableQuery` reports each query's label, start offset, duration and status to that run. When the
// fetch ends (success, failure, expiry) the run is saved (last 10) and printed in the dump. A foreground
// fetch binds nothing, so nothing is recorded or changed for it. Release builds contain none of this
// beyond the no-op `measured` and the label helper.

nonisolated enum QueryTiming {

    /// "HKQuantityTypeIdentifierHeartRate" -> "HeartRate".
    static func short(_ identifier: HKQuantityTypeIdentifier) -> String {
        identifier.rawValue.replacingOccurrences(of: "HKQuantityTypeIdentifier", with: "")
    }

    #if DEBUG
    @TaskLocal static var current: QueryTimingRun?

    /// Runs `body`; if `background`, records every query under it and saves the run when it ends.
    static func measured<T>(background: Bool, scope: String, store: QueryTimingStore = .shared,
                            _ body: () async throws -> T) async throws -> T {
        guard background else { return try await body() }
        let run = QueryTimingRun(scope: scope)
        do {
            let value = try await $current.withValue(run) { try await body() }
            store.append(run.finish(outcome: "ok"))
            return value
        } catch {
            store.append(run.finish(outcome: error is CancellationError ? "cancelled" : "error"))
            throw error
        }
    }
    #else
    static func measured<T>(background: Bool, scope: String, _ body: () async throws -> T) async throws -> T {
        try await body()
    }
    #endif
}

#if DEBUG

struct QuerySample: Codable, Equatable {
    var label: String
    /// Milliseconds from the start of the fetch to the start of this query.
    var startMs: Int
    var ms: Int
    /// ok | cancelled | error
    var status: String
}

struct QueryTimingEntry: Codable, Equatable {
    var date: Date
    var scope: String
    var totalMs: Int
    /// ok | cancelled | error
    var outcome: String
    var samples: [QuerySample]
}

nonisolated final class QueryTimingRun: @unchecked Sendable {
    let scope: String
    private let startedAt = Date()
    private let clock = ContinuousClock()
    private let t0: ContinuousClock.Instant
    private let lock = NSLock()
    private var samples: [QuerySample] = []

    init(scope: String) {
        self.scope = scope
        self.t0 = clock.now
    }

    static func ms(_ d: Duration) -> Int {
        let c = d.components
        return Int(c.seconds) * 1000 + Int(c.attoseconds / 1_000_000_000_000_000)
    }

    func record(label: String, start: ContinuousClock.Instant, end: ContinuousClock.Instant, status: String) {
        let s = QuerySample(label: label, startMs: Self.ms(t0.duration(to: start)),
                            ms: Self.ms(start.duration(to: end)), status: status)
        lock.lock(); samples.append(s); lock.unlock()
    }

    func finish(outcome: String) -> QueryTimingEntry {
        lock.lock(); defer { lock.unlock() }
        return QueryTimingEntry(date: startedAt, scope: scope, totalMs: Self.ms(t0.duration(to: clock.now)),
                                outcome: outcome, samples: samples)
    }
}

/// The last 10 background fetches' timings, in UserDefaults (DEBUG only, like the refresh-duration log).
nonisolated final class QueryTimingStore: @unchecked Sendable {
    static let shared = QueryTimingStore()
    static let key = "debug.queryTimings.v1"
    static let capacity = 10

    private let defaults: UserDefaults?
    private let lock = NSLock()

    init(defaults: UserDefaults? = UserDefaults(suiteName: SharedStore.appGroupID)) {
        self.defaults = defaults
    }

    func load() -> [QueryTimingEntry] {
        guard let data = defaults?.data(forKey: Self.key),
              let all = try? JSONDecoder().decode([QueryTimingEntry].self, from: data) else { return [] }
        return all
    }

    func append(_ entry: QueryTimingEntry) {
        lock.lock(); defer { lock.unlock() }
        var all = load()
        all.append(entry)
        if all.count > Self.capacity { all.removeFirst(all.count - Self.capacity) }
        if let data = try? JSONEncoder().encode(all) { defaults?.set(data, forKey: Self.key) }
    }
}

extension QueryTiming {

    /// One header line per run, then one line per label (count, total, max, first start, last end),
    /// slowest total first. Queries overlap, so per-label totals can add up to more than the run's wall time.
    static func lines(for e: QueryTimingEntry, timeZone: TimeZone = .current) -> [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        var out = ["  ⏱ queries [\(e.scope)] started \(f.string(from: e.date)): total=\(e.totalMs) ms outcome=\(e.outcome) queries=\(e.samples.count)"]
        let grouped = Dictionary(grouping: e.samples, by: \.label)
        let rows = grouped.map { (label, ss) -> (String, String, Int) in
            let total = ss.reduce(0) { $0 + $1.ms }
            let first = ss.map(\.startMs).min() ?? 0
            let last = ss.map { $0.startMs + $0.ms }.max() ?? 0
            let notOK = ss.filter { $0.status != "ok" }.count
            let line = "      \(label): \(ss.count)x total=\(total) ms max=\(ss.map(\.ms).max() ?? 0) ms"
                + " span=\(first)…\(last) ms" + (notOK > 0 ? " notOk=\(notOK)" : "")
            return (label, line, total)
        }
        for r in rows.sorted(by: { ($0.2, $1.0) > ($1.2, $0.0) }) { out.append(r.1) }
        return out
    }

    /// Prints every stored background run, oldest first. Read-only; returns the lines for tests.
    @discardableResult
    static func dump(store: QueryTimingStore = .shared) -> [String] {
        let entries = store.load()
        var lines = ["⏱ queryTimings (background fetches only): \(entries.count) run(s), newest last"]
        for e in entries { lines += self.lines(for: e) }
        print(lines.joined(separator: "\n"))
        return lines
    }
}

#endif
