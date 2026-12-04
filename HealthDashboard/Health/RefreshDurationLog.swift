import Foundation

// App-target only. Where a refresh came from, and (DEBUG only) a ring buffer of how long recent
// refreshes took, so a hang can be told apart from a slow fetch.

enum RefreshSource: String {
    case userTap, autoLoop, foreground, observer
}

/// Set by the fetch closure when it learns whether it attached to an in-flight fetch.
final class RefreshProbe {
    var joined = false
    /// The HealthKit fetch generation the result came from (see RefreshPipeline).
    var generation: Int?
}

#if DEBUG
struct RefreshDurationEntry: Codable, Equatable {
    var date: Date
    var ms: Int
    var outcome: String      // success | error | timeout
    var source: String
    var joined: Bool
    // App state and protected-data availability at the start and end of the run, so a run that sat
    // frozen in the background or behind a lock can be told apart from a slow one. Optional: entries
    // written before these existed still decode.
    var appStateStart: String? = nil
    var appStateEnd: String? = nil
    var protectedDataAtStart: Bool? = nil
    var protectedDataAtEnd: Bool? = nil
    /// Observer entries only: who called the HealthKit completion handler, as of this record
    /// (ObserverCompletionGate.Reason: work | timeout | earlyExit | error).
    var completedBy: String? = nil
    /// Entries with outcome=error: the error that ended the run.
    var errorDescription: String? = nil
    /// "full" or "narrow3": which HealthKit fetch the run used (observer runs only).
    var scope: String? = nil
}

struct RefreshDurationSummary: Equatable {
    var count: Int
    var p50: Int
    var p90: Int
    var max: Int
    var timeouts: Int
    /// Runs that exited early because protected data was unavailable (not included in p50/p90/max).
    var protectedDataUnavailable: Int = 0
    /// Runs that started or ended in the "background" app state, or with protected data unavailable at
    /// the start or end. "inactive" (e.g. the Health permission sheet is up) is not counted.
    var backgroundOrLocked: Int = 0
    /// Observer deliveries where HealthKit itself reported an error (not in p50/p90/max).
    var observerErrors: Int = 0
    /// Observer deliveries that exited because a permission prompt would be needed (not in p50/p90/max).
    var authorizationNeeded: Int = 0
}

enum RefreshDurationLog {
    static let key = "debug.refreshDurations.v1"
    static let protectedDataUnavailableOutcome = "protectedDataUnavailable"
    /// The HKObserverQuery callback itself received an error; no fetch was attempted.
    static let observerErrorOutcome = "observerError"
    static let capacity = 50

    private static var defaults: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }

    static func milliseconds(_ d: Duration) -> Int {
        let c = d.components
        return Int(c.seconds * 1000 + c.attoseconds / 1_000_000_000_000_000)
    }

    static func line(_ e: RefreshDurationEntry) -> String {
        "⏱ refresh: \(e.ms) ms, outcome=\(e.outcome), source=\(e.source), joined=\(e.joined)" + extras(e)
    }

    /// " completedBy=…" and " error=…", only when present (so lines for other entries are unchanged).
    private static func extras(_ e: RefreshDurationEntry) -> String {
        var s = ""
        if let c = e.completedBy { s += " completedBy=\(c)" }
        if let d = e.errorDescription { s += " error=\(d)" }
        return s
    }

    /// A short, single-line description of an error for the log.
    static func describe(_ error: Error) -> String {
        let text = "\(type(of: error)): \(error.localizedDescription)"
            .replacingOccurrences(of: "\n", with: " ")
        return text.count > 200 ? String(text.prefix(200)) + "…" : text
    }

    /// Local date and time, e.g. "2026-12-02 19:23:47 EST".
    static func timestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        return f.string(from: date)
    }

    static func record(_ entry: RefreshDurationEntry) {
        print(line(entry))
        var all = load()
        all.append(entry)
        if all.count > capacity { all.removeFirst(all.count - capacity) }
        if let data = try? JSONEncoder().encode(all) { defaults?.set(data, forKey: key) }
    }

    static func load() -> [RefreshDurationEntry] {
        guard let data = defaults?.data(forKey: key),
              let all = try? JSONDecoder().decode([RefreshDurationEntry].self, from: data) else { return [] }
        return all
    }

    static func isBackgroundOrLocked(_ e: RefreshDurationEntry) -> Bool {
        e.appStateStart == "background" || e.appStateEnd == "background"
            || e.protectedDataAtStart == false || e.protectedDataAtEnd == false
    }

    /// A run longer than the refresh watchdog: slow, or frozen while suspended or locked.
    static let longRunThresholdMs = Int(RefreshTuning.refreshTimeoutSeconds * 1000)

    static func longRunLine(_ e: RefreshDurationEntry) -> String {
        func tri<T>(_ a: T?, _ b: T?) -> String { "\(a.map { "\($0)" } ?? "nil")→\(b.map { "\($0)" } ?? "nil")" }
        return "  ⏱ long: \(e.ms) ms outcome=\(e.outcome) source=\(e.source)"
            + " appState=\(tri(e.appStateStart, e.appStateEnd))"
            + " protectedData=\(tri(e.protectedDataAtStart, e.protectedDataAtEnd))"
            + extras(e) + (e.scope.map { " scope=\($0)" } ?? "") + " at=\(timestamp(e.date))"
    }

    /// One line per run that started or ended in the background (or with protected data unavailable):
    /// duration, outcome, source, joined, and the app-state / protected-data flags.
    static func backgroundLine(_ e: RefreshDurationEntry) -> String {
        func tri<T>(_ a: T?, _ b: T?) -> String { "\(a.map { "\($0)" } ?? "nil")→\(b.map { "\($0)" } ?? "nil")" }
        return "  ⏱ background: \(e.ms) ms outcome=\(e.outcome) source=\(e.source) joined=\(e.joined)"
            + " appState=\(tri(e.appStateStart, e.appStateEnd))"
            + " protectedData=\(tri(e.protectedDataAtStart, e.protectedDataAtEnd))"
            + extras(e) + (e.scope.map { " scope=\($0)" } ?? "") + " at=\(timestamp(e.date))"
    }

    /// Nearest-rank percentiles over the stored entries.
    static func summary(of entries: [RefreshDurationEntry]) -> RefreshDurationSummary {
        let skipped: Set<String> = [RefreshDurationLog.protectedDataUnavailableOutcome, ObserverPreflight.authorizationNeededOutcome,
                                    RefreshDurationLog.observerErrorOutcome]
        let timed = entries.filter { !skipped.contains($0.outcome) }
        let sorted = timed.map(\.ms).sorted()
        func pct(_ p: Double) -> Int {
            guard !sorted.isEmpty else { return 0 }
            let rank = Int((p * Double(sorted.count)).rounded(.up))
            return sorted[Swift.max(0, Swift.min(sorted.count - 1, rank - 1))]
        }
        return RefreshDurationSummary(
            count: entries.count,
            p50: pct(0.5),
            p90: pct(0.9),
            max: sorted.last ?? 0,
            timeouts: entries.filter { $0.outcome == "timeout" }.count,
            protectedDataUnavailable: entries.filter { $0.outcome == RefreshDurationLog.protectedDataUnavailableOutcome }.count,
            backgroundOrLocked: entries.filter(isBackgroundOrLocked).count,
            observerErrors: entries.filter { $0.outcome == RefreshDurationLog.observerErrorOutcome }.count,
            authorizationNeeded: entries.filter { $0.outcome == ObserverPreflight.authorizationNeededOutcome }.count
        )
    }

    @discardableResult
    static func dumpRefreshDurations() -> String {
        let entries = load()
        let s = summary(of: entries)
        var line = "⏱ refreshDurations: count=\(s.count) p50=\(s.p50) ms p90=\(s.p90) ms max=\(s.max) ms timeouts=\(s.timeouts)"
            + " protectedDataUnavailable=\(s.protectedDataUnavailable) authorizationNeeded=\(s.authorizationNeeded) observerErrors=\(s.observerErrors)"
            + " backgroundOrLocked=\(s.backgroundOrLocked) at=\(timestamp(Date()))"
        // Every run over the watchdog threshold, so frozen runs can be told apart from slow ones.
        for e in entries where e.ms > longRunThresholdMs { line += "\n" + longRunLine(e) }
        // Every run that touched the background or a locked device, same set as backgroundOrLocked.
        for e in entries where isBackgroundOrLocked(e) { line += "\n" + backgroundLine(e) }
        // Runs that started and never finished (killed, or frozen with no later finish).
        for m in RunMarkers.unfinished() { line += "\n" + RunMarkers.line(m) }
        print(line)
        return line
    }
}
#endif
