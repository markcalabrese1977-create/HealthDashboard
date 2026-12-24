import Foundation

// App-target only. Past days of the weekly card come from the verdict log; today comes from the live
// result. No engine run. Displayed truth is DisplayedTruth.resolve (raw truth + the previous day's
// record), checked against ReadinessEngine.evaluate() in DisplayedTruthTests.

struct WeeklyVerdictInput: Equatable {
    /// Today's truth counts only when the live result was evaluated on history that ends today. A result
    /// computed from cached history ending on an earlier day (first open of a day, before the fetch
    /// lands) is not today's verdict, and an empty result is not a verdict at all.
    static func todayTruth(live: ReadinessResult, historyLastDayISO: String?, todayISO: String) -> ReadinessStatus? {
        guard historyLastDayISO == todayISO, live != .empty else { return nil }
        return live.truth
    }

    /// The verdict log. Only the week's days and the day before the week matter (see `relevant`).
    var records: [DailyVerdictRecord]
    /// Today's displayed truth from the live evaluation; nil before the first evaluation of this launch.
    var todayTruth: ReadinessStatus?
    /// F-18: a record exists before the records given (see WeeklyVerdicts.hasRecordBeforeWindow).
    var hasRecordBeforeWindow: Bool = false
}

enum WeeklyVerdicts {

    static func score(_ status: ReadinessStatus) -> Int {
        switch status {
        case .green: return 2
        case .yellow: return 1
        case .red: return 0
        }
    }

    /// One score per scored day, in the order of `days`. A past day with no log record is dropped; so is
    /// today when there is no live truth yet.
    static func scores(days: [String], todayISO: String, input: WeeklyVerdictInput) -> (scores: [Int], dropped: [String]) {
        let byDate = Dictionary(input.records.map { ($0.dateISO, $0) }, uniquingKeysWith: { _, last in last })
        var out: [Int] = []
        var dropped: [String] = []
        for day in days {
            if day == todayISO {
                if let t = input.todayTruth { out.append(score(t)) } else { dropped.append(day) }
                continue
            }
            guard let record = byDate[day] else { dropped.append(day); continue }
            let prevISO = previousDayISO(day)
            let previous = prevISO.flatMap { byDate[$0] }
            let earlier = input.hasRecordBeforeWindow || (prevISO.map { p in input.records.contains { $0.dateISO < p } } ?? false)
            out.append(score(DisplayedTruth.resolve(raw: record.rawTruth, previous: previous, hasEarlierRecord: earlier)))
        }
        return (out, dropped)
    }

    /// The records that can change the week's result: the week's days and the day before the first one.
    /// Used as the cache key, so unrelated churn in the 30-day log does not rebuild the card.
    static func relevant(records: [DailyVerdictRecord], weekStartISO: String) -> [DailyVerdictRecord] {
        let floor = previousDayISO(weekStartISO) ?? weekStartISO
        return records.filter { $0.dateISO >= floor }.sorted { $0.dateISO < $1.dateISO }
    }

    /// F-18: whether records older than `relevant` keeps can change the week. Only when the day before the
    /// week has no record: then the week's first missing day is a gap (older record exists) or a first run.
    static func hasRecordBeforeWindow(records: [DailyVerdictRecord], weekStartISO: String) -> Bool {
        let floor = previousDayISO(weekStartISO) ?? weekStartISO
        return !records.contains { $0.dateISO == floor } && records.contains { $0.dateISO < floor }
    }

    static func previousDayISO(_ iso: String) -> String? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: iso),
              let prev = Calendar.current.date(byAdding: .day, value: -1, to: d) else { return nil }
        return f.string(from: prev)
    }

    /// ISO (Monday-anchored) week start, as yyyy-MM-dd, matching WeeklySummary's window.
    static func weekStartISO(today: Date) -> String {
        let cal = Calendar(identifier: .iso8601)
        let start = cal.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: start)
    }
}

extension WeeklySummary {
    /// Per-day verdict scores for the week, from the verdict log (past days) and the live result (today).
    /// Never runs the engine. The card shows "n of m days" when days with no log record were dropped.
    static func build(history: [DailyHealthPoint], verdicts: WeeklyVerdictInput, today: Date = Date()) -> WeeklySummary? {
        assemble(history: history, today: today) { thisWeek in
            let r = WeeklyVerdicts.scores(days: thisWeek.map(\.dayISO),
                                          todayISO: LiveEvaluationPolicy.todayISO(now: today),
                                          input: verdicts)
            return r.scores
        }
    }
}
