import Foundation

// One pure function per signal: value, delta, baseline name, unit, precision and tone, from the engine's
// ReadinessResult. Every surface (tiles, detail, Trends, Watch) renders a MetricDisplay; none computes
// its own delta, baseline, rounding or colour.
//
// Baselines: the engine returns deltas, not baselines (only effBase). For RHR, HRV (ms), sleep (target),
// temp and RR the engine delta is exactly `cur - base`, so baseline = cur - delta, where `cur` MUST be
// the `history.last` point the engine evaluated (never the snapshot). BaselineIdentityTests pins this
// against an independent median. Efficiency uses result.effBase directly. A nil delta means a nil
// baseline: there is no fallback median. TODO(Phase 8): expose rhrBase/hrvBase/sleepTarget/tempBase/
// rrBase/trimpBase on ReadinessResult, then delete this derivation.

nonisolated struct MetricDisplay: Equatable {
    let signal: MetricSignal
    let valueText: String           // "64", "8h 15m", "36.28", "87%"; "—" when absent
    let unit: String                // "bpm", "ms", "°C", "br/min", ""
    let trueDelta: Double?          // in delta units; never rounded
    let deltaDecimals: Int
    let deltaText: String?          // signed, SignedFormat: "+1.9", "−0.3"
    let deltaUnit: String           // "bpm", "ms", "h", "°C", "br/min", "pp"
    let percentText: String?        // HRV only: "+14%"
    let baselineName: BaselineName?
    let baselineValue: Double?
    let baselineText: String?
    let tone: MetricTone
    /// Why there is no baseline, when there is none by design ("not scored").
    let unavailableNote: String?

    /// Unit for a tile value: none when the value is "—".
    var tileUnit: String { valueText == "—" ? "" : unit }

    /// "+1.9 bpm"
    var deltaWithUnit: String? {
        guard let deltaText else { return nil }
        return deltaUnit.isEmpty ? deltaText : "\(deltaText) \(deltaUnit)"
    }

    /// "+1.9 bpm vs 28d median"
    var deltaLine: String? {
        guard let w = deltaWithUnit else { return nil }
        guard let baselineName else { return w }
        return "\(w) \(baselineName.suffix)"
    }

    /// Unsigned magnitude at the display precision, for compact surfaces that draw their own arrow.
    var deltaMagnitudeText: String? {
        trueDelta.map { String(format: "%.\(deltaDecimals)f", abs($0)) }
    }

    /// The delta as displayed (true value rounded to the display step).
    var displayedDelta: Double? {
        trueDelta.map { ($0 * pow(10, Double(deltaDecimals))).rounded() / pow(10, Double(deltaDecimals)) }
    }
}

nonisolated enum MetricPresentation {

    // MARK: Engine-scored signals

    static func rhr(result: ReadinessResult, today: DailyHealthPoint?) -> MetricDisplay {
        let cur = today?.restingHR
        return engine(.rhr, cur: cur, delta: result.rhrDelta,
                      valueText: cur.map { "\(Int($0.rounded()))" }, unit: "bpm",
                      decimals: 1, deltaUnit: "bpm", name: .median28,
                      baselineText: { String(format: "%.1f bpm", $0) },
                      tone: { d, _ in MetricBands.tone(rhrDelta: d, current: cur ?? 0) })
    }

    static func hrv(result: ReadinessResult, today: DailyHealthPoint?) -> MetricDisplay {
        let cur = today?.hrvMS
        var out = engine(.hrv, cur: cur, delta: result.hrvDelta,
                         valueText: cur.map { "\(Int($0.rounded()))" }, unit: "ms",
                         decimals: 0, deltaUnit: "ms", name: .median28,
                         baselineText: { String(format: "%.1f ms", $0) },
                         tone: { d, base in
                             base > 0 ? MetricBands.tone(hrvFraction: d / base, current: cur ?? 0) : .neutral
                         })
        if let c = cur, let d = result.hrvDelta, c - d > 0 {
            out = MetricDisplay(signal: out.signal, valueText: out.valueText, unit: out.unit,
                                trueDelta: out.trueDelta, deltaDecimals: out.deltaDecimals,
                                deltaText: out.deltaText, deltaUnit: out.deltaUnit,
                                percentText: SignedFormat.number(d / (c - d) * 100, decimals: 0) + "%",
                                baselineName: out.baselineName, baselineValue: out.baselineValue,
                                baselineText: out.baselineText, tone: out.tone, unavailableNote: nil)
        }
        return out
    }

    static func sleep(result: ReadinessResult, today: DailyHealthPoint?) -> MetricDisplay {
        let cur = today?.sleepHours
        return engine(.sleep, cur: cur, delta: result.sleepDelta,
                      valueText: cur.map { SignedFormat.duration($0) }, unit: "",
                      decimals: 1, deltaUnit: "h", name: .sleepTarget,
                      baselineText: { SignedFormat.duration($0) },
                      tone: { d, _ in MetricBands.tone(sleepDelta: d) })
    }

    static func wristTemp(result: ReadinessResult, today: DailyHealthPoint?) -> MetricDisplay {
        let cur = today?.wristTempDeltaC     // stored as absolute °C despite the name
        return engine(.wristTemp, cur: cur, delta: result.tempDelta,
                      valueText: cur.map { String(format: "%.2f", $0) }, unit: "°C",
                      decimals: 1, deltaUnit: "°C", name: .median28,
                      baselineText: { String(format: "%.2f °C", $0) },
                      tone: { d, _ in MetricBands.tone(tempDelta: d, corroborated: result.tempCorroborated) })
    }

    static func respRate(result: ReadinessResult, today: DailyHealthPoint?) -> MetricDisplay {
        let cur = today?.respiratoryRate
        return engine(.respRate, cur: cur, delta: result.rrDelta,
                      valueText: cur.map { String(format: "%.1f", $0) }, unit: "br/min",
                      decimals: 1, deltaUnit: "br/min", name: .median28,
                      baselineText: { String(format: "%.1f br/min", $0) },
                      tone: { d, _ in MetricBands.tone(respDelta: d) })
    }

    /// Efficiency reads the engine's own effCur / effBase / effDelta; the baseline is not derived.
    static func sleepEfficiency(result: ReadinessResult) -> MetricDisplay {
        let pp = result.effDelta.map { $0 * 100 }
        return MetricDisplay(
            signal: .sleepEfficiency,
            valueText: result.effCur.map { "\(Int(($0 * 100).rounded()))%" } ?? "—",
            unit: "",
            trueDelta: pp, deltaDecimals: 0,
            deltaText: pp.map { SignedFormat.number($0, decimals: 0) }, deltaUnit: "pp",
            percentText: nil,
            baselineName: result.effBase == nil ? nil : .norm28,
            baselineValue: result.effBase,
            baselineText: result.effBase.map { "\(Int(($0 * 100).rounded()))%" },
            tone: .neutral,   // S3: the efficiency score is retired; the tile measures, it does not judge
            unavailableNote: nil
        )
    }

    // MARK: Signals the engine does not expose a baseline for

    static func trainingLoad(today: DailyHealthPoint?) -> MetricDisplay {
        unscored(.trainingLoad, value: today?.dailyTrimp, note: "not scored")
    }

    static func strengthLoad(today: DailyHealthPoint?) -> MetricDisplay {
        unscored(.strengthLoad, value: today?.mechanicalLoad, note: "not scored")
    }

    static func spo2(today: DailyHealthPoint?) -> MetricDisplay {
        unscored(.spo2, value: today?.spo2Pct, note: "baseline not exposed")
    }

    // MARK: Builders

    private static func engine(
        _ signal: MetricSignal,
        cur: Double?, delta: Double?,
        valueText: String?, unit: String,
        decimals: Int, deltaUnit: String, name: BaselineName,
        baselineText: (Double) -> String,
        tone: (_ delta: Double, _ base: Double) -> MetricTone
    ) -> MetricDisplay {
        // baseline = cur - delta; no delta (or no current value) means no baseline.
        let base: Double? = (cur != nil && delta != nil) ? cur! - delta! : nil
        let toneValue: MetricTone = (delta != nil && base != nil) ? tone(delta!, base!) : .neutral
        return MetricDisplay(
            signal: signal,
            valueText: valueText ?? "—", unit: unit,
            trueDelta: delta, deltaDecimals: decimals,
            deltaText: delta.map { SignedFormat.number($0, decimals: decimals) }, deltaUnit: deltaUnit,
            percentText: nil,
            baselineName: base == nil ? nil : name,
            baselineValue: base,
            baselineText: base.map(baselineText),
            tone: toneValue,
            unavailableNote: nil
        )
    }

    private static func unscored(_ signal: MetricSignal, value: Double?, note: String) -> MetricDisplay {
        MetricDisplay(
            signal: signal,
            valueText: value.map { "\(Int($0.rounded()))" } ?? "—", unit: "",
            trueDelta: nil, deltaDecimals: 0, deltaText: nil, deltaUnit: "",
            percentText: nil, baselineName: nil, baselineValue: nil, baselineText: nil,
            tone: .neutral, unavailableNote: note
        )
    }
}
