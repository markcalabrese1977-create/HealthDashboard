import Foundation

/// One quantity sample reduced to what the daily average needs.
nonisolated struct WindowSample: Equatable {
    var start: Date
    var end: Date
    var value: Double
}

/// The pure averaging step of `HealthKitManager.fetchSleepWindowDailyAverage`: noon-to-noon buckets labelled
/// by wake-up day (the windows and labels are SleepWindowAveraging's, shared with the RHR/HRV fetches).
nonisolated enum SleepWindowDailyAverage {
    enum Mode: Equatable {
        /// Weight each sample by its duration, splitting samples across noon boundaries. Right for interval
        /// series (wrist temperature, respiratory rate). A zero-duration sample has zero weight.
        case durationWeighted
        /// Plain mean of the samples by start time. Right for instantaneous readings (oxygenSaturation: 516
        /// samples, all 0.0 s, so the weighted path produced no value on any day).
        case plainMean
    }

    static func dailyAverages(_ samples: [WindowSample], widenedStart: Date, end: Date,
                              mode: Mode, calendar cal: Calendar) -> [String: Double] {
        var sumByDay: [String: Double] = [:]
        var weightByDay: [String: Double] = [:]

        switch mode {
        case .plainMean:
            for s in samples where s.start >= widenedStart && s.start < end {
                let key = SleepWindowAveraging.labelISO(for: SleepWindowAveraging.windowStart(for: s.start, calendar: cal), calendar: cal)
                sumByDay[key, default: 0] += s.value
                weightByDay[key, default: 0] += 1
            }

        case .durationWeighted:
            // Unchanged from the original inline loop.
            for s in samples {
                var curStart = max(s.start, widenedStart)
                let sampleEnd = min(s.end, end)

                while curStart < sampleEnd {
                    let windowStart = SleepWindowAveraging.windowStart(for: curStart, calendar: cal)
                    let nextBoundary = cal.date(byAdding: .day, value: 1, to: windowStart)! // next noon
                    let curEnd = min(sampleEnd, nextBoundary)

                    let key = SleepWindowAveraging.labelISO(for: windowStart, calendar: cal)
                    let w = curEnd.timeIntervalSince(curStart)

                    sumByDay[key, default: 0] += s.value * w
                    weightByDay[key, default: 0] += w

                    curStart = curEnd
                }
            }
        }

        var out: [String: Double] = [:]
        for (day, w) in weightByDay where w > 0 {
            out[day] = (sumByDay[day] ?? 0) / w
        }
        return out
    }
}
