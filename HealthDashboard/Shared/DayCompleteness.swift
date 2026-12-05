import Foundation

// "Today so far" rule: a value for the current wall-clock day is partial. It is labelled, and never
// compared against completed days. Pure; `now` is injectable.
nonisolated enum DayCompleteness {

    /// Built exactly as ReadinessEngine builds its day key: current calendar, `%04d-%02d-%02d`.
    static func todayISO(now: Date = Date(), calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// True when `dayISO` is before today. nil (no history) counts as complete: nothing to caveat.
    static func isComplete(dayISO: String?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let dayISO else { return true }
        return dayISO < todayISO(now: now, calendar: calendar)
    }

    /// "TRIMP score", or "TRIMP score · today so far" while the day is still running.
    static func subtitle(_ base: String, dayISO: String?, now: Date = Date(), calendar: Calendar = .current) -> String {
        isComplete(dayISO: dayISO, now: now, calendar: calendar) ? base : "\(base) · today so far"
    }
}
