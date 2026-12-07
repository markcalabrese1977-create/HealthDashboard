import Foundation

// The engine's scoring bands, mirrored for display. Tone ("does the engine award or deduct points for
// this reading?") and chart minimum span both come from this one table. ReadinessEngine.evaluate() is
// not modified or called from here; MetricToneTests drives the real engine across every boundary so a
// change to a band there fails a test here.
//
// Source lines (ReadinessEngine.swift, as of the R0 merge; they drift, so search the matching
// "// <signal> score" comment in evaluate()): HRV :124-146, RHR :151-165, sleep :172-184,
// efficiency :192-205, temp :209-215, RR :228-233. Band thresholds are named in ReadinessTuning.

nonisolated enum MetricSignal: String, CaseIterable {
    case rhr, hrv, sleep, wristTemp, respRate, sleepEfficiency, spo2, sleepQuality, trainingLoad, strengthLoad
}

nonisolated enum MetricTone: Equatable {
    case favorable      // the engine awards points
    case unfavorable    // the engine deducts points
    case neutral        // the engine scores 0 (or does not score this signal)
}

/// Which baseline a delta is measured against; its label is what the UI says instead of "vs avg".
nonisolated enum BaselineName: Equatable {
    case median28       // 28-day median of prior days, plausibility-filtered
    case sleepTarget    // max(7 h, 28-day median sleep)
    case norm28         // 28-day median efficiency

    var label: String {
        switch self {
        case .median28:    return "28-day median"
        case .sleepTarget: return "Sleep target"
        case .norm28:      return "28-day norm"
        }
    }

    /// Short form for a delta line: "+1.9 bpm vs 28d median".
    var suffix: String {
        switch self {
        case .median28:    return "vs 28d median"
        case .sleepTarget: return "vs target"
        case .norm28:      return "vs 28d norm"
        }
    }
}

nonisolated enum MetricBands {

    // MARK: Engine thresholds

    static let rhrNeutralBpm = 2.0           // |d| <= 2 scores 0; < -2 awards +1; > +2 deducts
    static let rhrPlausible = 35.0...110.0   // outside this the engine does not score RHR
    static let hrvDownFraction = 0.05        // pct < -5% deducts
    static let hrvUpFraction = 0.08          // pct > +8% awards +1 (+2 above +20%)
    static let hrvPlausible = 5.0...250.0
    static let sleepShortHours = 0.5         // target - cur > 0.5 deducts
    static let sleepAboveHours = 0.5         // cur > median + 0.5 awards +1 (see tone(sleep:) note)
    static let tempUpC = 0.2                 // d > +0.2 deducts when corroborated (R1); a drop is never scored
    static let respUpBrPerMin = 1.0          // d >= +1.0 deducts; a drop is never scored
    static let efficiencyDrop = 0.04         // d < -0.04 deducts; an improvement is never scored

    // MARK: Tone

    static func tone(rhrDelta d: Double, current: Double) -> MetricTone {
        guard rhrPlausible.contains(current) else { return .neutral }
        if d > rhrNeutralBpm { return .unfavorable }
        if d < -rhrNeutralBpm { return .favorable }
        return .neutral
    }

    /// `fraction` = delta / baseline (0.139 = +13.9%).
    static func tone(hrvFraction f: Double, current: Double) -> MetricTone {
        guard hrvPlausible.contains(current) else { return .neutral }
        if f < -hrvDownFraction { return .unfavorable }
        if f > hrvUpFraction { return .favorable }
        return .neutral
    }

    /// `d` = sleep − target. The engine awards +1 at `cur > median + 0.5`; target = max(7, median), so the
    /// two agree whenever the median is at least 7 h. Below that the engine can award +1 below target
    /// (the #12 area, left alone): this rule then stays neutral rather than show a false green.
    static func tone(sleepDelta d: Double) -> MetricTone {
        if d < -sleepShortHours { return .unfavorable }
        if d > sleepAboveHours { return .favorable }
        return .neutral
    }

    /// R1: an uncorroborated rise (`corroborated == false`) is not scored by the engine, so it is neutral here.
    /// nil (no raw signal, or an older result) keeps the plain band.
    static func tone(tempDelta d: Double, corroborated: Bool? = nil) -> MetricTone {
        if corroborated == false { return .neutral }
        return d > tempUpC ? .unfavorable : .neutral
    }

    static func tone(respDelta d: Double) -> MetricTone { d >= respUpBrPerMin ? .unfavorable : .neutral }

    /// `d` on the engine's 0–1 scale.
    static func tone(efficiencyDelta d: Double) -> MetricTone { d < -efficiencyDrop ? .unfavorable : .neutral }

    // MARK: Chart minimum span

    /// Width of the engine's first scoring step, in the series' own units. `reference` (a baseline or the
    /// series median) is needed where the step is relative.
    static func firstStep(_ signal: MetricSignal, reference: Double?) -> Double? {
        switch signal {
        case .rhr:             return rhrNeutralBpm
        case .hrv:             return reference.map { hrvDownFraction * $0 }
        case .sleep:           return sleepShortHours
        case .wristTemp:       return tempUpC
        case .respRate:        return respUpBrPerMin
        case .sleepEfficiency: return efficiencyDrop
        case .spo2:            return 1.0
        case .sleepQuality:    return 15.0                  // verdict bands 55/70/85
        case .trainingLoad:    return reference.map { 0.2 * $0 }   // engine ratio 1.2x
        case .strengthLoad:    return reference.map { 0.2 * $0 }   // no engine band: by analogy to TRIMP
        }
    }

    /// Minimum y-span for a sparkline: three first steps (two verdict bands for Sleep Quality), so a move
    /// at the first scoring threshold takes about a third of the chart. nil = no minimum.
    static func chartSpan(_ signal: MetricSignal, reference: Double?) -> Double? {
        guard let step = firstStep(signal, reference: reference), step > 0 else { return nil }
        return signal == .sleepQuality ? step * 2 : step * 3
    }

    // MARK: Weekly neutral band (week-over-week arrows)

    /// The engine's neutral half-width as a week-over-week threshold, in the metric's own display units
    /// (HRV as a fraction of the prior-week mean, efficiency in percentage points).
    static func weeklyNeutral(title: String) -> Double? {
        switch title {
        case "Resting HR": return rhrNeutralBpm
        case "HRV":        return hrvDownFraction
        case "Sleep":      return sleepShortHours
        case "Sleep Eff":  return efficiencyDrop * 100
        case "Resp Rate":  return respUpBrPerMin
        default:           return nil
        }
    }
}
