import Foundation

/// DEBUG diagnostic (S3 C follow-up): what the existing SpO2 score bands would say about each of the last 28
/// days now that daily SpO2 flows. Pure and read-only; nothing is stored and the engine is not touched.
/// It restates the engine's rule with the engine's own constants (ReadinessTuning.baselineMaxDays,
/// spo2Band1Drop, spo2Band2Drop): baseline = median of the non-nil spo2Pct of up to `baselineMaxDays` days
/// before the day (the engine's baselineSlice, which excludes the day itself); score = 0 when the drop
/// (baseline - mean) is <= band 1, -1 when <= band 2, else -2. With no prior SpO2 value there is no baseline
/// and the score is 0 (the engine has no minimum-count constant for SpO2 beyond one value).
nonisolated enum SpO2Last28 {
    struct Row: Equatable {
        var dayISO: String
        var mean: Double?
        var baseline: Double?
        var score: Int
        var delta: Double? { (mean != nil && baseline != nil) ? mean! - baseline! : nil }
    }

    static func rows(_ points: [DailyHealthPoint], days: Int = 28) -> [Row] {
        let all: [Row] = points.indices.map { i in
            let prior = Array(points[..<i].suffix(ReadinessTuning.baselineMaxDays)).compactMap { $0.spo2Pct }
            let base = median(prior)
            let mean = points[i].spo2Pct
            var score = 0
            if let mean, let base {
                let drop = base - mean
                if drop <= ReadinessTuning.spo2Band1Drop { score = 0 }
                else if drop <= ReadinessTuning.spo2Band2Drop { score = -1 }
                else { score = -2 }
            }
            return Row(dayISO: points[i].dayISO, mean: mean, baseline: base, score: score)
        }
        return Array(all.suffix(days))
    }

    /// `of` counts the listed days that have a daily mean.
    static func daysBelowZero(_ rows: [Row]) -> (below: Int, of: Int) {
        (rows.filter { $0.score < 0 }.count, rows.filter { $0.mean != nil }.count)
    }

    static func lines(_ rows: [Row]) -> [String] {
        func f(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "—" }
        var out = rows.map { r in
            let d = r.delta.map { String(format: "%+.1f", $0) } ?? "—"
            return "  \(r.dayISO) | mean \(f(r.mean)) | base \(f(r.baseline)) | delta \(d) | score \(r.score)"
        }
        let c = daysBelowZero(rows)
        out.append("  days below 0: \(c.below) of \(c.of)")
        return out
    }

    /// Same median as ReadinessEngine.evaluate's nested helper.
    private static func median(_ xs: [Double]) -> Double? {
        let s = xs.sorted()
        guard !s.isEmpty else { return nil }
        if s.count % 2 == 1 { return s[s.count / 2] }
        return (s[(s.count / 2) - 1] + s[s.count / 2]) / 2.0
    }

    #if DEBUG
    static func dump(_ points: [DailyHealthPoint]) {
        print("🫁 SpO2 last28")
        for l in lines(rows(points)) { print(l) }
    }
    #endif
}
