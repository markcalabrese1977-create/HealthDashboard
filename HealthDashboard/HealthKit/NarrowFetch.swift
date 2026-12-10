import Foundation

// App-target only. The narrow background fetch: in the background only, the two heavy sleep-window
// queries (raw heart-rate and raw HRV samples across the window) re-read the last few nights and reuse
// the stored nights for the rest. Everything here is pure so it can be tested on fixtures; the HealthKit
// calls stay in HealthKitManager.
//
// What is narrowed, and what is not:
//   - the raw HR / HRV sample queries start at the first of the last `nights` nights;
//   - the sleep-stage query stays the full 28 days. "Staged data present" (which asleep values count) is
//     decided over the whole window, so narrowing it could change which samples count for a recent
//     night. Keeping it makes a recent night's value identical to the full fetch's by construction.
//   - every other fetch (steps, workouts, respiratory rate, ...) is unchanged.

nonisolated enum FetchScope: Equatable {
    case full
    case narrow(nights: Int)

    /// "full" / "narrow3", for the refreshDurations dump.
    var label: String {
        switch self {
        case .full: return "full"
        case .narrow(let n): return "narrow\(n)"
        }
    }
}

nonisolated struct FetchPlan {
    var scope: FetchScope
    /// The stored history the narrow fetch reuses (empty for a full fetch).
    var stored: [DailyHealthPoint]
    /// S2: whether this fetch may issue the per-workout effort queries (false for background observer runs,
    /// which read the effort cache only).
    var queryEffort: Bool = true

    static let full = FetchPlan(scope: .full, stored: [])
}

nonisolated enum NarrowFetchPolicy {
    /// Nights re-queried by a narrow fetch.
    static let nights = 3
    static let windowDays = 28
    /// A narrow fetch is allowed only if a FULL fetch completed within this long: late revisions to older
    /// nights are picked up by full fetches, so they may not be skipped for longer than this.
    static let maxFullFetchAgeSeconds: TimeInterval = 24 * 3600

    static func isoDay(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// The wake-day labels of the last `nights` nights, ending with today.
    static func recentNights(now: Date, nights: Int = NarrowFetchPolicy.nights, calendar: Calendar) -> [String] {
        let today = calendar.startOfDay(for: now)
        return (0..<nights).reversed().compactMap { back in
            calendar.date(byAdding: .day, value: -back, to: today).map { isoDay($0, calendar: calendar) }
        }
    }

    /// Full unless every condition for reuse holds: background, a full fetch within 24 h, and stored
    /// history that covers every day from the start of the window through yesterday.
    static func decide(isBackground: Bool, stored: [DailyHealthPoint], lastFullFetchAt: Date?,
                       now: Date, calendar: Calendar = .current) -> FetchScope {
        guard isBackground else { return .full }
        guard let lastFullFetchAt,
              now.timeIntervalSince(lastFullFetchAt) >= 0,
              now.timeIntervalSince(lastFullFetchAt) <= maxFullFetchAgeSeconds else { return .full }

        let today = calendar.startOfDay(for: now)
        let have = Set(stored.map(\.dayISO))
        for back in 1..<windowDays {      // today-27 ... yesterday
            guard let d = calendar.date(byAdding: .day, value: -back, to: today),
                  have.contains(isoDay(d, calendar: calendar)) else { return .full }
        }
        return .narrow(nights: nights)
    }

    /// The per-night dictionary a full fetch would have produced: the narrow fetch's value for the recent
    /// nights (including "no value"), the stored value for every other night of the window.
    static func merged(narrow: [String: Double], stored: [DailyHealthPoint],
                       field: (DailyHealthPoint) -> Double?, recentNights: Set<String>,
                       windowDays days: [String]) -> [String: Double] {
        let storedByDay = Dictionary(stored.map { ($0.dayISO, $0) }, uniquingKeysWith: { _, last in last })
        var out: [String: Double] = [:]
        for day in days {
            if recentNights.contains(day) {
                if let v = narrow[day] { out[day] = v }
            } else if let p = storedByDay[day], let v = field(p) {
                out[day] = v
            }
        }
        return out
    }
}

/// When the last FULL fetch completed (App Group defaults).
nonisolated enum FullFetchClock {
    static let key = "fetch.lastFullFetchAt.v1"
    private static var shared: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }

    static func last(defaults: UserDefaults? = nil) -> Date? {
        let t = (defaults ?? shared)?.double(forKey: key) ?? 0
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    static func mark(_ date: Date, defaults: UserDefaults? = nil) {
        (defaults ?? shared)?.set(date.timeIntervalSince1970, forKey: key)
    }
}
