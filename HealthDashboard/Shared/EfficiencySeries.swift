import Foundation

// Per-night sleep efficiency for every display that plots or averages it. One definition: the
// engine's own guarded `ReadinessEngine.efficiency` (nil on nights it rejects), never a raw
// asleep/in-bed ratio computed in a view.
nonisolated enum EfficiencySeries {

    /// One entry per point, in order; nil where the engine rejects the night.
    static func perNight(_ points: [DailyHealthPoint]) -> [Double?] {
        points.map { ReadinessEngine.efficiency(asleep: $0.sleepHours, inBed: $0.sleepInBedHours, awakeMinutes: $0.sleepAwakeMinutes) }
    }

    /// Mean of the accepted nights, in percent (0–120 scale); nil when no night is accepted.
    static func averagePercent(_ points: [DailyHealthPoint]) -> Double? {
        let vals = perNight(points).compactMap { $0 }
        guard !vals.isEmpty else { return nil }
        return vals.reduce(0, +) / Double(vals.count) * 100
    }
}
