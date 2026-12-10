import Foundation

// Calendar-day alignment for every chart. A series is N slots, one per calendar day ending at the last
// history day; a day with no point (or no value) is nil. Charts position by slot, so a missing day is a
// gap, never a squeeze. Pure and `nonisolated`.
nonisolated enum DaySeries {

    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// Whole days since 1970-01-01 for a "yyyy-MM-dd" string; nil if malformed.
    static func dayIndex(_ iso: String) -> Int? {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        else { return nil }
        return Int((date.timeIntervalSince1970 / 86_400).rounded())
    }

    /// `n` slots ending at the last point's day. `values[i]` belongs to `dayISOs[i]`.
    static func aligned(dayISOs: [String], values: [Double?], days n: Int) -> [Double?] {
        guard n > 0, let lastISO = dayISOs.last, let end = dayIndex(lastISO) else { return [] }
        var byDay: [Int: Double] = [:]
        for (iso, v) in zip(dayISOs, values) {
            if let d = dayIndex(iso), let v { byDay[d] = v }
        }
        return (0..<n).map { byDay[end - (n - 1 - $0)] }
    }

    static func aligned(_ points: [DailyHealthPoint], days n: Int, value: (DailyHealthPoint) -> Double?) -> [Double?] {
        aligned(dayISOs: points.map(\.dayISO), values: points.map(value), days: n)
    }

    /// The ISO day `offset` days from `iso` (negative = earlier); nil if malformed.
    static func dayISO(offset: Int, from iso: String) -> String? {
        guard let i = dayIndex(iso) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: Double(i + offset) * 86_400))
    }

    /// "Dec 5". Falls back to the ISO string if malformed.
    static func shortDate(_ iso: String) -> String {
        guard let i = dayIndex(iso) else { return iso }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MMM d"
        return f.string(from: Date(timeIntervalSince1970: Double(i) * 86_400))
    }

    /// "28 days · Nov 8–Dec 5", for a visible chart caption.
    static func caption(days n: Int, endISO: String?) -> String {
        guard let endISO, let end = dayIndex(endISO) else { return "\(n) days" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "MMM d"
        let start = Date(timeIntervalSince1970: Double(end - (n - 1)) * 86_400)
        let last = Date(timeIntervalSince1970: Double(end) * 86_400)
        return "\(n) days · \(f.string(from: start))–\(f.string(from: last))"
    }

    /// VoiceOver label: "Resting HR, last 7 days, latest 64".
    static func accessibilityLabel(name: String, days n: Int, latest: String?) -> String {
        latest.map { "\(name), last \(n) days, latest \($0)" } ?? "\(name), last \(n) days"
    }
}
