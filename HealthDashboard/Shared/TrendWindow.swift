import Foundation

// Trends card windows: a 7-slot calendar-day series ending at the last history day (for the sparkline and
// "latest"), and avg / range over the 7 calendar days BEFORE the last day, with n stated. The last day is
// excluded from avg/range because it may be partial ("today so far") and must never be compared with
// completed days. Pure.
nonisolated struct TrendWindow: Equatable {
    let slots: [Double?]          // 7 calendar days ending at the last history day
    let latest: Double?           // last non-nil slot
    let latestIndex: Int?         // index within `slots`
    let avg: Double?              // mean of the 7 days before the last day
    let min: Double?
    let max: Double?
    let n: Int                    // days with a value in that prior window

    static func make(dayISOs: [String], values: [Double?]) -> TrendWindow {
        let eight = DaySeries.aligned(dayISOs: dayISOs, values: values, days: 8)
        guard eight.count == 8 else {
            return TrendWindow(slots: [], latest: nil, latestIndex: nil, avg: nil, min: nil, max: nil, n: 0)
        }
        let slots = Array(eight[1..<8])
        let prior = eight[0..<7].compactMap { $0 }
        let idx = slots.lastIndex(where: { $0 != nil })
        return TrendWindow(
            slots: slots,
            latest: idx.flatMap { slots[$0] },
            latestIndex: idx,
            avg: prior.isEmpty ? nil : prior.reduce(0, +) / Double(prior.count),
            min: prior.min(), max: prior.max(), n: prior.count
        )
    }
}
