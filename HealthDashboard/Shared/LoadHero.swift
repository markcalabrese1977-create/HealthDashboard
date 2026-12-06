import Foundation

// The hero of a daily-event metric (Training Load, Strength Load). A rest day has no value, and a value from
// an earlier day must never read as today's: it is always labelled with its date. Pure.
nonisolated struct LoadHero: Equatable {
    /// The big number, or "—" when there is no session in the window.
    let value: String
    /// What the number is: "today so far", a date ("Dec 5"), or an explanation.
    let caption: String?

    /// `format` renders a load value (the metric's own formatter).
    static func make(dayISOs: [String], values: [Double?], now: Date = Date(),
                     calendar: Calendar = .current, format: (Double) -> String) -> LoadHero {
        guard let lastISO = dayISOs.last else { return LoadHero(value: "—", caption: "No data yet") }
        let running = !DayCompleteness.isComplete(dayISO: lastISO, now: now, calendar: calendar)
        let lastValue = (values.last ?? nil).flatMap { $0 > 0 ? $0 : nil }

        if let v = lastValue {
            return LoadHero(value: format(v), caption: running ? "today so far" : DaySeries.shortDate(lastISO))
        }
        // The last day has no session.
        if running { return LoadHero(value: "0", caption: "today so far") }

        // A completed day with no session: show the most recent session, dated.
        for (iso, v) in zip(dayISOs, values).reversed() {
            if let v, v > 0 { return LoadHero(value: format(v), caption: "last session \(DaySeries.shortDate(iso))") }
        }
        return LoadHero(value: "—", caption: "No sessions in the last 28 days")
    }
}
