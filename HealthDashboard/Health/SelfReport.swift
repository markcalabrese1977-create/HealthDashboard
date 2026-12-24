import Foundation

// S1: morning self-rating gate. S2 removed the manual session rating: the stored fields below stay decodable
// but are no longer written (the session side comes from Apple Effort and EP load, see WorkoutEffortCache). Display and storage only: nothing here is read by
// ReadinessEngine (a source-scan test enforces that).

enum MorningReadiness: String, CaseIterable {
    case ready, holdBack, takeItEasy, skipped

    var title: String {
        switch self {
        case .ready: return "Ready"
        case .holdBack: return "Hold back"
        case .takeItEasy: return "Take it easy"
        case .skipped: return "Skipped"
        }
    }

    /// Same scale as ReadinessStatus severity (green 0, yellow 1, red 2). nil for skipped.
    var severity: Int? {
        switch self {
        case .ready: return 0
        case .holdBack: return 1
        case .takeItEasy: return 2
        case .skipped: return nil
        }
    }
}

/// Legacy values of the removed session rating, kept so stored reports still decode.
enum SessionRating: String, CaseIterable {
    case strong, normal, poor
    var title: String { rawValue.capitalized }
}

/// One day's self-report. Stored as raw strings so a value written by a newer build survives a
/// read-modify-write here; every field is optional, so older stores decode.
struct DailySelfReport: Codable, Equatable {
    var morningReadiness: String? = nil
    var ratedAt: Date? = nil
    var sessionRating: String? = nil
    var sessionRatedAt: Date? = nil
    /// The verdict at the moment it was first shown beside the rating (reveal time). Written once by
    /// SelfReportStore.captureReveal; later rewrites of the day's verdict record never change these.
    var revealedDisplayed: String? = nil
    var revealedRaw: String? = nil
    var revealedTotal: Int? = nil
    var revealedAt: Date? = nil
    /// F-59: the settled morning verdict, the day's last verdict record written before
    /// SelfReportSettleRule.cutoffHour, stored once by the first stored write at or after it
    /// (SelfReportStore.captureSettle). settledAt set with no values = no record was written before the cutoff.
    var settledDisplayed: String? = nil
    var settledRaw: String? = nil
    var settledTotal: Int? = nil
    var settledAt: Date? = nil

    var morning: MorningReadiness? { morningReadiness.flatMap(MorningReadiness.init(rawValue:)) }
    var session: SessionRating? { sessionRating.flatMap(SessionRating.init(rawValue:)) }
}

enum SelfReportMatch {
    enum Direction: Equatable { case match, dashboardHarsher, dashboardSofter }

    static func severity(_ s: ReadinessStatus) -> Int {
        switch s { case .green: return 0; case .yellow: return 1; case .red: return 2 }
    }

    /// nil for a skipped rating.
    static func direction(rating: MorningReadiness, displayed: ReadinessStatus) -> Direction? {
        guard let r = rating.severity else { return nil }
        let d = severity(displayed)
        return d == r ? .match : (d > r ? .dashboardHarsher : .dashboardSofter)
    }
}

enum SelfReportGate {
    /// Local hour at which the morning gate starts. From local midnight until this hour nothing is withheld
    /// and no morning rating is accepted for the new day.
    static let selfReportGateStartHour = SelfReportRevealRule.selfReportGateStartHour

    static func dayISO(_ date: Date, calendar: Calendar = .current) -> String {
        WidgetFreshness.dayISO(date, calendar: calendar)
    }

    private static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func previousDayISO(of dateISO: String) -> String? {
        guard let d = isoFormatter.date(from: dateISO) else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return utc.date(byAdding: .day, value: -1, to: d).map { isoFormatter.string(from: $0) }
    }

    static func isNightWindow(_ now: Date, calendar: Calendar = .current) -> Bool {
        SelfReportRevealRule.isNightWindow(now, calendar: calendar)
    }

    /// The state the widget projection and Watch payload carry as `todayRevealed`: the TRUE rated state
    /// (false whenever today is unrated, at any hour). The night guard is applied at render time instead.
    static func todayRevealedState(now: Date, reports: [String: DailySelfReport], calendar: Calendar = .current) -> Bool {
        reports[dayISO(now, calendar: calendar)]?.morningReadiness != nil
    }

    /// True when today's verdict and values must not be shown: past the night window, no morning entry.
    static func isWithheld(now: Date, reports: [String: DailySelfReport], calendar: Calendar = .current) -> Bool {
        !isNightWindow(now, calendar: calendar) && reports[dayISO(now, calendar: calendar)]?.morningReadiness == nil
    }

    static func acceptsMorning(now: Date, reports: [String: DailySelfReport], calendar: Calendar = .current) -> Bool {
        isWithheld(now: now, reports: reports, calendar: calendar)
    }

}

/// F-59: when the morning verdict counts as settled.
enum SelfReportSettleRule {
    /// Local hour. The day's last verdict record written before this hour is the settled verdict.
    static let cutoffHour = 11
}

enum SelfReportStore {
    static let key = "health.selfReport.v1"

    /// F-59: settle the day's morning verdict. Called on every stored verdict-log write with the log as it
    /// stood BEFORE that write (VerdictLogWriteHook). The first such write at or after the cutoff hour stores
    /// the day's record from that log, i.e. the last one written before the cutoff, and never again.
    /// No record before the cutoff stores settledAt alone. Creates the day's report if it is not rated yet
    /// (a later rating keeps the settled values). Display and storage only: the engine never reads it.
    @discardableResult
    static func captureSettle(now: Date = Date(), incomingDateISO: String, logBefore: [DailyVerdictRecord],
                              calendar: Calendar = .current) -> Bool {
        let day = SelfReportGate.dayISO(now, calendar: calendar)
        guard incomingDateISO == day,
              calendar.component(.hour, from: now) >= SelfReportSettleRule.cutoffHour else { return false }
        var all = load()
        var r = all[day] ?? DailySelfReport()
        guard r.settledAt == nil else { return false }
        if let record = logBefore.first(where: { $0.dateISO == day }),
           let t = SelfReportReveal.truths(for: day, log: logBefore) {
            r.settledDisplayed = t.displayed.rawValue
            r.settledRaw = t.raw.rawValue
            r.settledTotal = record.rawTotal
        }
        r.settledAt = now
        all[day] = r
        save(all)
        return true
    }

    private static var defaults: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }

    static func load() -> [String: DailySelfReport] {
        guard let data = defaults?.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: DailySelfReport].self, from: data)
        else { return [:] }
        return decoded
    }

    private static func save(_ all: [String: DailySelfReport]) {
        if let data = try? JSONEncoder().encode(all) { defaults?.set(data, forKey: key) }
    }

    /// Write-once per day. Returns whether it was stored.
    @discardableResult
    static func setMorning(_ m: MorningReadiness, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        var all = load()
        guard SelfReportGate.acceptsMorning(now: now, reports: all, calendar: calendar) else { return false }
        let day = SelfReportGate.dayISO(now, calendar: calendar)
        var r = all[day] ?? DailySelfReport()
        r.morningReadiness = m.rawValue
        r.ratedAt = now
        all[day] = r
        save(all)
        return true
    }

    /// Reveal-time capture, write-once per day. At the first moment today has both a morning entry (rating or
    /// skip) and a verdict to show, stores that verdict on today's report. "A verdict to show" = the newest
    /// history point is today AND the log has today's record: the engine dates its record by the clock, so a
    /// run on history that still ends yesterday writes a "today" record from yesterday's data (the guard the
    /// card line used before). Later rewrites of the day's record never change what was captured.
    /// Returns whether it stored. Display and storage only: the engine never reads it.
    @discardableResult
    static func captureReveal(now: Date = Date(), latestPointDayISO: String?, log: [DailyVerdictRecord],
                              calendar: Calendar = .current) -> Bool {
        var all = load()
        let day = SelfReportGate.dayISO(now, calendar: calendar)
        guard var r = all[day], r.morningReadiness != nil, r.revealedAt == nil,
              latestPointDayISO == day,
              let record = log.first(where: { $0.dateISO == day }),
              let t = SelfReportReveal.truths(for: day, log: log)
        else { return false }
        r.revealedDisplayed = t.displayed.rawValue
        r.revealedRaw = t.raw.rawValue
        r.revealedTotal = record.rawTotal
        r.revealedAt = now
        all[day] = r
        save(all)
        return true
    }

}

enum SelfReportReveal {
    /// Raw and displayed truth for a day, from the verdict log. Displayed = DisplayedTruth.resolve with
    /// the previous day's record. nil when the log has no record for that day (fetch not landed).
    static func truths(for dateISO: String, log: [DailyVerdictRecord]) -> (raw: ReadinessStatus, displayed: ReadinessStatus)? {
        guard let rec = log.first(where: { $0.dateISO == dateISO }) else { return nil }
        let prevISO = SelfReportGate.previousDayISO(of: dateISO)
        let previous = prevISO.flatMap { p in log.first { $0.dateISO == p } }
        let earlier = prevISO.map { p in log.contains { $0.dateISO < p } } ?? false
        return (rec.rawTruth, DisplayedTruth.resolve(raw: rec.rawTruth, previous: previous, hasEarlierRecord: earlier))
    }

    /// "You: <rating> · Dashboard: <verdict at reveal>"; nil for skipped or unrated; "You: <rating>" until a
    /// verdict has been captured. Reads only the captured values, so it does not change during the day.
    /// F-59: when the verdict has changed since rating, the line says so: against the settled verdict once it
    /// exists, otherwise against `current` (today's displayed verdict).
    static func line(report: DailySelfReport?, current: ReadinessStatus? = nil) -> String? {
        guard let m = report?.morning, m != .skipped else { return nil }
        guard let shown = report?.revealedDisplayed.flatMap(ReadinessStatus.init(rawValue:)) else { return "You: \(m.title)" }
        let same = "You: \(m.title) · Dashboard: \(shown.title)"
        if let settled = report?.settledDisplayed.flatMap(ReadinessStatus.init(rawValue:)) {
            return settled == shown ? same : "You: \(m.title) · Dashboard when you rated: \(shown.title), settled: \(settled.title)"
        }
        if let current, current != shown { return "You: \(m.title) · Dashboard when you rated: \(shown.title), now \(current.title)" }
        return same
    }

    /// One DEBUG dump line per day: the verdict captured at reveal and the latest record side by side. The
    /// match label uses the captured verdict; a row with none falls back to the latest, marked unreliable.
    static func dumpLine(dateISO: String, report: DailySelfReport, log: [DailyVerdictRecord], calendar: Calendar = .current,
                         sessions: String = "", writes: [VerdictWriteEntry] = []) -> String {
        let latest = self.truths(for: dateISO, log: log)
        let morning = report.morning
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "HH:mm"
        var rating = "rating=\(report.morningReadiness ?? "—")"
        if let at = report.ratedAt {
            let late = calendar.component(.hour, from: at) >= 12 ? " LATE" : ""
            rating += " (\(f.string(from: at))\(late))"
        }
        let atReveal = report.revealedAt == nil ? nil : report.revealedDisplayed.flatMap(ReadinessStatus.init(rawValue:))
        let atRevealText: String
        if let shown = report.revealedDisplayed, let at = report.revealedAt {
            atRevealText = "atReveal=[displayed=\(shown) raw=\(report.revealedRaw ?? "n/a")"
                + " total=\(report.revealedTotal.map(String.init) ?? "n/a") at \(f.string(from: at))]"
        } else {
            atRevealText = "atReveal=n/a"
        }
        let latestTotal = log.first(where: { $0.dateISO == dateISO })?.rawTotal
        let latestText = latest.map {
            "latest=[displayed=\($0.displayed.rawValue) raw=\($0.raw.rawValue) total=\(latestTotal.map(String.init) ?? "n/a")]"
        } ?? "latest=n/a"
        // F-59: the label compares the rating with the settled verdict. Captured at reveal but not settled yet:
        // "pending". Neither value: the latest record, marked unreliable (as before).
        let settled = report.settledDisplayed.flatMap(ReadinessStatus.init(rawValue:))
        let settledText: String
        if let s = settled, let at = report.settledAt {
            settledText = "settled=[displayed=\(s.rawValue) raw=\(report.settledRaw ?? "n/a")"
                + " total=\(report.settledTotal.map(String.init) ?? "n/a") at \(f.string(from: at))]"
        } else if report.settledAt != nil {
            settledText = String(format: "settled=none before %02d:00", SelfReportSettleRule.cutoffHour)
        } else {
            settledText = atReveal != nil ? "settled=pending" : "settled=n/a"
        }
        let neither = atReveal == nil && report.settledAt == nil
        let unreliable = neither && latest != nil ? " (latest, unreliable)" : ""
        let truthText = "\(atRevealText) \(settledText) \(latestText)\(unreliable)"
        var direction = "n/a"
        if let m = morning, m.severity != nil {
            if let shown = settled ?? (neither ? latest?.displayed : nil),
               let d = SelfReportMatch.direction(rating: m, displayed: shown) {
                switch d {
                case .match: direction = "match"
                case .dashboardHarsher: direction = "dashboard harsher"
                case .dashboardSofter: direction = "dashboard softer"
                }
            } else if report.settledAt != nil {
                direction = "no settle"
            } else if atReveal != nil {
                direction = "pending"
            }
        }
        let manual = manualInputChangedBeforeSettle(dateISO: dateISO, writes: writes, calendar: calendar)
            ? " (manual input before settle)" : ""
        return "  \(dateISO) | \(rating) | \(truthText) | \(direction)\(manual) | \(sessions)"
    }

    /// F-59 dump marker: the day's writes before the cutoff carry more than one manual (pain, sick) pair. A
    /// change made before the day's first write is not seen (no earlier entry for that day to compare with).
    static func manualInputChangedBeforeSettle(dateISO: String, writes: [VerdictWriteEntry], calendar: Calendar) -> Bool {
        let p = dateISO.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, let cutoff = calendar.date(from: DateComponents(
            year: p[0], month: p[1], day: p[2], hour: SelfReportSettleRule.cutoffHour)) else { return false }
        let pairs = writes.filter { $0.dateISO == dateISO && $0.date < cutoff }.map { "\($0.pain)|\($0.sick)" }
        return Set(pairs).count > 1
    }
}
