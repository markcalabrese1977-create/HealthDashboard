import Foundation

// Detail stat cells over calendar-day windows (not "the last N readings"), with n stated so a gap is
// visible instead of silently averaged over. Pure.
nonisolated struct WindowedStats: Equatable {
    /// Mean of the 7 calendar days BEFORE the last history day (today excluded); n = days with a value.
    let sevenDayAvg: Double?
    let sevenDayN: Int
    /// Min / max over the 28 calendar days ending at the last history day; n = days with a value.
    let low: Double?
    let high: Double?
    let rangeN: Int

    static func make(dayISOs: [String], values: [Double?]) -> WindowedStats {
        let slots = DaySeries.aligned(dayISOs: dayISOs, values: values, days: 28)
        guard slots.count == 28 else {
            return WindowedStats(sevenDayAvg: nil, sevenDayN: 0, low: nil, high: nil, rangeN: 0)
        }
        let week = slots[20..<27].compactMap { $0 }       // 7 days before slot 27 (the last day)
        let all = slots.compactMap { $0 }
        return WindowedStats(
            sevenDayAvg: week.isEmpty ? nil : week.reduce(0, +) / Double(week.count),
            sevenDayN: week.count,
            low: all.min(), high: all.max(), rangeN: all.count
        )
    }

    /// "63.9 bpm · n=7" style suffix for a stat cell.
    static func nText(_ n: Int, of total: Int) -> String { "n=\(n) of \(total)" }
}
