import Foundation

// App-target only. The per-night averaging step of fetchSleepWindowRHR / fetchSleepWindowHRV, pulled out
// unchanged so the narrow and the full fetch share one implementation and a fixture test can compare them.
// Samples are summed in the order given (the queries sort ascending), so a subset that preserves order
// gives bit-identical sums for the nights it covers.

nonisolated enum SleepWindowAveraging {

    /// Start of the noon->noon sleep window a time belongs to.
    static func windowStart(for date: Date, calendar cal: Calendar) -> Date {
        let sod = cal.startOfDay(for: date)
        let noon = cal.date(byAdding: .hour, value: 12, to: sod)!
        return (date < noon) ? cal.date(byAdding: .day, value: -1, to: noon)! : noon
    }

    /// The wake-day label of a sleep window.
    static func labelISO(for windowStart: Date, calendar cal: Calendar) -> String {
        let labelDate = cal.date(byAdding: .day, value: 1, to: windowStart)!
        return NarrowFetchPolicy.isoDay(labelDate, calendar: cal)
    }

    /// Averages `samples` per night, counting only samples that fall inside that night's merged asleep
    /// intervals. `samples` are already source-filtered (Apple Watch only).
    static func averageByNight(samples: [(start: Date, value: Double)],
                               mergedAsleepByDay: [String: [(Date, Date)]],
                               calendar cal: Calendar) -> (averages: [String: Double], counts: [String: Int]) {
        var sumByDay: [String: Double] = [:]
        var countByDay: [String: Int] = [:]

        for s in samples {
            let key = labelISO(for: windowStart(for: s.start, calendar: cal), calendar: cal)

            guard let intervals = mergedAsleepByDay[key] else { continue }
            guard intervals.contains(where: { s.start >= $0.0 && s.start < $0.1 }) else { continue }

            sumByDay[key, default: 0] += s.value
            countByDay[key, default: 0] += 1
        }

        var out: [String: Double] = [:]
        for (day, count) in countByDay where count > 0 {
            out[day] = (sumByDay[day] ?? 0) / Double(count)
        }
        return (out, countByDay)
    }
}
