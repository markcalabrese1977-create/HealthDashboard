import SwiftUI

// MARK: - Metric kind

enum HealthMetric: String, Identifiable {
    case rhr
    case hrv
    case sleep
    case wristTemp
    case respRate
    case sleepEff
    case sleepEfficiency
    case spo2
    case trainingLoad
    case strengthLoad

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rhr:      return "Resting HR"
        case .hrv:      return "HRV"
        case .sleep:    return "Sleep"
        case .wristTemp: return "Wrist Temp"
        case .respRate: return "Resp Rate"
        case .sleepEff:         return "Sleep Quality"
        case .sleepEfficiency:  return "Sleep Efficiency"
        case .spo2:             return "SpO2"
        case .trainingLoad: return "Training Load"
        case .strengthLoad: return "Strength Load"
        }
    }

    var unit: String {
        switch self {
        case .rhr:      return "bpm"
        case .hrv:      return "ms"
        case .sleep:    return "h"
        case .wristTemp: return "°C"
        case .respRate: return "br/min"
        case .sleepEff:         return ""
        case .sleepEfficiency:  return "%"
        case .spo2:             return "%"
        case .trainingLoad: return ""
        case .strengthLoad: return ""
        }
    }

    var systemImage: String {
        switch self {
        case .rhr:      return "heart.fill"
        case .hrv:      return "waveform.path.ecg"
        case .sleep:    return "bed.double.fill"
        case .wristTemp: return "thermometer"
        case .respRate: return "lungs.fill"
        case .sleepEff:         return "bed.double.fill"
        case .sleepEfficiency:  return "bed.double.fill"
        case .spo2:             return "drop.fill"
        case .trainingLoad: return "bolt.heart.fill"
        case .strengthLoad: return "dumbbell.fill"
        }
    }

    var higherIsBetter: Bool {
        switch self {
        case .rhr, .wristTemp, .respRate: return false
        case .trainingLoad, .strengthLoad: return false
        case .hrv, .sleep, .sleepEff, .sleepEfficiency, .spo2: return true
        }
    }

    var explanation: String {
        switch self {
        case .rhr:
            return "Resting heart rate reflects cardiovascular efficiency and recovery state. A lower value than your baseline suggests good recovery. Elevated values — especially combined with low HRV — often indicate accumulated fatigue, stress, or early illness."
        case .hrv:
            return "Heart rate variability measures variation between heartbeats during sleep. Higher values indicate your autonomic nervous system is in a parasympathetic (recovery) state. HRV is the most sensitive early signal of training stress, poor sleep, or oncoming illness."
        case .sleep:
            return "Total asleep time is the foundation of recovery. Consistently hitting your personal target supports hormone regulation, muscle repair, and cognitive function. Even one night significantly below baseline meaningfully impairs next-day performance."
        case .wristTemp:
            return "Wrist skin temperature during sleep deviates from your personal baseline when your body is fighting inflammation, illness, or significant physical stress. Elevations above +0.3°C above your baseline are worth monitoring alongside other signals."
        case .respRate:
            return "Breathing rate during sleep is a sensitive early warning signal. Elevated respiratory rate — even 1–2 br/min above your baseline — often appears 1–2 days before other illness symptoms become obvious. It also rises with significant training load."
        case .sleepEff:
            return "Sleep Quality is a 0–100 composite of sleep architecture (deep/REM/core vs your baseline), duration against a dynamic need, efficiency (latency + wake-after-onset), fragmentation (discrete awakenings), and schedule consistency. Each night is scored against an expanding baseline of your prior nights; the 28-day chart is the composite over time."
        case .sleepEfficiency:
            return "Sleep efficiency measures how much of your time in bed was actually spent asleep (asleep ÷ in-bed, minimum 5-minute gap required). A lower value than your 28-day norm can point to a restless night or trouble falling asleep. It is shown for information: over 325 nights it showed no relation to next-day HRV, resting heart rate or wrist temperature, so it does not change your readiness score."
        case .spo2:
            return "Blood oxygen saturation measures how well your lungs are oxygenating your blood during sleep. Values consistently below your personal baseline may indicate breathing disruptions during sleep."
        case .trainingLoad:
            return "Training Load (TRIMP) quantifies cardiovascular training stress using the Bannister formula — workout duration scaled by intensity relative to your max and resting HR. Scores elevated above your baseline indicate a high-stress training day; tracking trends over 7–28 days reveals accumulated fatigue or effective load management."
        case .strengthLoad:
            return "Strength Load is an intensity-weighted volume score from ElitePerformance, calculated as Σ(load × reps × load/e1RM) per set. It captures both volume and relative intensity. Track trends over 7–28 days alongside TRIMP to monitor total training stress across modalities."
        }
    }

    /// A daily-EVENT metric: a session produces load and a rest day produces none (stored as nil). Nil here is
    /// zero load, not missing data, so it is charted as bars with empty rest-day slots and summarised per session.
    var isDailyEvent: Bool { self == .trainingLoad || self == .strengthLoad }

    func values(from history: [DailyHealthPoint]) -> [Double?] {
        history.map { point in
            switch self {
            case .rhr:      return point.restingHR
            case .hrv:      return point.hrvMS
            case .sleep:    return point.sleepHours
            case .wristTemp: return point.wristTempDeltaC
            case .respRate: return point.respiratoryRate
            case .sleepEff:
                // Composite series (Phase 6 precondition): the persisted per-night score.
                return point.sleepCompositeScore
            case .sleepEfficiency:
                return ReadinessEngine.efficiency(asleep: point.sleepHours, inBed: point.sleepInBedHours,
                                                  awakeMinutes: point.sleepAwakeMinutes)
            case .spo2:         return point.spo2Pct
            case .trainingLoad:  return point.dailyTrimp
            case .strengthLoad:  return point.mechanicalLoad
            }
        }
    }

    /// The presentation signal this metric charts (nil: no engine band, so no minimum span).
    var signal: MetricSignal? {
        switch self {
        case .rhr: return .rhr
        case .hrv: return .hrv
        case .sleep: return .sleep
        case .wristTemp: return .wristTemp
        case .respRate: return .respRate
        case .sleepEff: return .sleepQuality
        case .sleepEfficiency: return .sleepEfficiency
        case .spo2: return .spo2
        case .trainingLoad: return .trainingLoad
        case .strengthLoad: return .strengthLoad
        }
    }

    func formatValue(_ v: Double) -> String {
        switch self {
        case .rhr:      return "\(Int(v.rounded())) bpm"
        case .hrv:      return "\(Int(v.rounded())) ms"
        case .sleep:     return SignedFormat.duration(v)
        // Absolute skin temperature (the stored series is °C, not a deviation): never signed.
        case .wristTemp: return String(format: "%.2f °C", v)
        case .respRate: return String(format: "%.1f br/min", v)
        case .sleepEff:         return "\(Int(v.rounded()))"
        case .sleepEfficiency:  return "\(Int((v * 100).rounded()))%"
        case .spo2:             return "\(Int(v.rounded()))%"
        case .trainingLoad:  return "\(Int(v.rounded()))"
        case .strengthLoad:  return v >= 1000 ? String(format: "%.1fK", v / 1000) : "\(Int(v.rounded()))"
        }
    }
}

// MARK: - Detail text (pure, so the strings are testable without a view)

enum MetricDetailText {

    /// The one MetricDisplay for a detail metric; nil for the composite (no engine delta).
    static func display(metric: HealthMetric, result: ReadinessResult, today: DailyHealthPoint?) -> MetricDisplay? {
        switch metric {
        case .rhr:             return MetricPresentation.rhr(result: result, today: today)
        case .hrv:             return MetricPresentation.hrv(result: result, today: today)
        case .sleep:           return MetricPresentation.sleep(result: result, today: today)
        case .wristTemp:       return MetricPresentation.wristTemp(result: result, today: today)
        case .respRate:        return MetricPresentation.respRate(result: result, today: today)
        case .sleepEfficiency: return MetricPresentation.sleepEfficiency(result: result)
        case .spo2:            return MetricPresentation.spo2(today: today)
        case .trainingLoad:    return MetricPresentation.trainingLoad(today: today)
        case .strengthLoad:    return MetricPresentation.strengthLoad(today: today)
        case .sleepEff:        return nil
        }
    }

    /// "Today's context" text, gated by the engine's tone so it never claims a contribution the engine
    /// did not score.
    static func interpretation(metric: HealthMetric, display d: MetricDisplay?, formatBaseline: String?) -> String {
        guard let d else {
            return "Sleep Quality is a composite of the night; it is shown for context and is not compared with a baseline here."
        }
        if let note = d.unavailableNote {
            switch metric {
            case .strengthLoad:
                return "Strength Load is not scored against a baseline. It feeds sleep-quality strain and training-stress trends, but not the readiness score."
            case .trainingLoad:
                return "Training Load has no baseline exposed yet (\(note)), so it is not compared here. Its effect on readiness is applied inside the engine."
            default:
                return "No baseline is exposed for \(metric.title) yet (\(note)), so it is not compared here."
            }
        }
        guard let delta = d.trueDelta, let base = formatBaseline, d.baselineValue != nil else {
            return "Not enough data yet to interpret this metric against your baseline."
        }
        let baseName = d.baselineName?.label.lowercased() ?? "baseline"
        let dir = delta >= 0 ? "above" : "below"
        let size = d.deltaLine.map { "\($0)" } ?? ""
        // F-64: efficiency has not been scored since S3-B (tone is always neutral), so it gets its own plain
        // sentence instead of the neutral "within the range the engine scores" wording.
        if metric == .sleepEfficiency {
            return "\(metric.title) is \(Int(abs(delta).rounded())) pp \(dir) your \(baseName) of \(base). It is shown for reference and does not count toward readiness."
        }
        switch d.tone {
        case .favorable:
            return "\(metric.title) is \(dir) your \(baseName) of \(base) (\(size)). The engine counts this in your favour today."
        case .unfavorable:
            return "\(metric.title) is \(dir) your \(baseName) of \(base) (\(size)). This is contributing to today's readiness score."
        case .neutral:
            return "\(metric.title) is within the range the engine scores as neutral against your \(baseName) of \(base) (\(size)). It is not affecting today's readiness score."
        }
    }

    /// The hero's delta line for every metric except the engine-sourced efficiency and wrist-temp heroes.
    static func deltaLine(metric: HealthMetric, delta d: Double) -> String {
        switch metric {
        case .sleep:
            return "\(SignedFormat.durationDelta(d)) vs baseline"
        case .sleepEff:
            return "\(SignedFormat.number(d, decimals: 0)) vs baseline"
        case .sleepEfficiency:
            return "\(SignedFormat.number(d * 100, decimals: 0)) pp vs norm"
        case .trainingLoad:
            return "\(SignedFormat.number(d, decimals: 0)) pts vs baseline"
        case .strengthLoad:
            return "\(SignedFormat.number(d / 1000, decimals: 1))K vs baseline"
        default:
            return "\(SignedFormat.number(d, decimals: 1)) \(metric.unit) vs baseline"
        }
    }

    /// Engine-sourced efficiency delta (0–1 scale in, percentage points out).
    static func efficiencyDeltaLine(delta: Double, base: Double) -> String {
        "\(SignedFormat.number(delta * 100, decimals: 0)) pp vs \(Int((base * 100).rounded()))% norm"
    }

    /// Wrist-temp hero: headline is the engine deviation, subline the absolute reading vs baseline.
    /// `current` is the engine's own absolute reading (`history.last`); baseline = current − delta.
    static func wristTempHero(tempDelta: Double?, current: Double?) -> (headline: String, subline: String)? {
        guard let d = tempDelta, let cur = current else { return nil }
        return (
            headline: "\(SignedFormat.number(d, decimals: 1)) °C",
            subline: String(format: "%.2f °C vs %.2f °C baseline", cur, cur - d)
        )
    }
}

// MARK: - Detail view

struct MetricDetailView: View {
    let metric: HealthMetric
    let history: [DailyHealthPoint]
    let readiness: ReadinessResult

    private var allValues: [Double?] { metric.values(from: history) }

    /// 28 calendar-day slots ending at the last history day (nil = gap in the line).
    private var chartValues: [Double?] {
        DaySeries.aligned(dayISOs: history.map(\.dayISO), values: allValues, days: 28)
    }

    private var chartSpan: Double? {
        guard let signal = metric.signal else { return nil }
        return MetricBands.chartSpan(signal, reference: baseline ?? hdMedian(chartValues.compactMap { $0 }))
    }
    private var presentValues: [Double] { allValues.compactMap { $0 } }

    private var display: MetricDisplay? {
        MetricDetailText.display(metric: metric, result: readiness, today: history.last)
    }

    /// The engine baseline (nil when the engine does not expose one: no fallback median).
    private var baseline: Double? { display?.baselineValue }

    private var todayValue: Double? { presentValues.last }

    private var stats: WindowedStats {
        // Event metrics: a rest day is not a reading, so the windows hold sessions only.
        WindowedStats.make(dayISOs: history.map(\.dayISO),
                           values: metric.isDailyEvent ? DayBarsLayout.sessions(allValues) : allValues)
    }

    private func countNote(_ n: Int, of total: Int) -> String {
        metric.isDailyEvent ? DayBarsText.sessionsNote(n) : WindowedStats.nText(n, of: total)
    }

    private var delta: Double? { display?.trueDelta }

    private var deltaColor: Color { color(for: display?.tone ?? .neutral) }

    private func color(for tone: MetricTone) -> Color {
        switch tone {
        case .favorable:   return .green
        case .unfavorable: return .orange
        case .neutral:     return .secondary
        }
    }

    private var interpretation: String {
        MetricDetailText.interpretation(metric: metric, display: display,
                                        formatBaseline: baseline.map { metric.formatValue($0) })
    }

    private var baselineCellLabel: String { display?.baselineName?.label ?? "28-day baseline" }

    private var baselineCellValue: String {
        if let b = baseline { return metric.formatValue(b) }
        return display?.unavailableNote ?? "—"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {

                // MARK: Hero value
                if metric == .sleepEff, let sq = readiness.sleepQuality, sq != .unavailable {
                    // Sleep Quality composite (Phase 5) — today-only. The 28-day chart below
                    // stays on the efficiency input series (there is no per-day composite).
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(Int(sq.composite.rounded()))")
                            .font(.system(size: 48, weight: .bold, design: .rounded))
                        Text("\(sq.verdict.title) · composite / 100")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(sq.message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4)
                } else if metric == .sleepEff {
                    // No attached result yet (first launch after an update, or the stored one is for
                    // another day): same identity as the tile, from the night's persisted composite.
                    let model = SleepQualityTileModel.make(sleepQuality: readiness.sleepQuality,
                                                           lastPoint: history.last)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.value)
                            .font(.system(size: 48, weight: .bold, design: .rounded))
                        Text("\(model.subtitle) · composite / 100")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                } else if metric == .sleepEfficiency {
                    // Efficiency hero: values sourced from the engine (same computation the
                    // detractor fired on) — not re-derived from history so the tile's norm
                    // always matches the value that set the readiness flag.
                    VStack(alignment: .leading, spacing: 4) {
                        if let cur = readiness.effCur {
                            Text("\(Int((cur * 100).rounded()))%")
                                .font(.system(size: 48, weight: .bold, design: .rounded))
                            if let base = readiness.effBase, let delta = readiness.effDelta {
                                Text(MetricDetailText.efficiencyDeltaLine(delta: delta, base: base))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(deltaColor)
                            } else if let base = readiness.effBase {
                                Text("Norm: \(Int((base * 100).rounded()))%")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("—")
                                .font(.system(size: 48, weight: .bold, design: .rounded))
                                .foregroundStyle(.secondary)
                            Text("Efficiency unavailable last night")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                } else {
                VStack(alignment: .leading, spacing: 4) {
                    if metric == .wristTemp {
                        // The stored series is absolute °C. The hero is the engine's deviation
                        // from the 28-day baseline (same number as the dashboard tile), with the
                        // absolute reading and baseline as the subline.
                        if let hero = MetricDetailText.wristTempHero(tempDelta: readiness.tempDelta,
                                                                     current: history.last?.wristTempDeltaC) {
                            Text(hero.headline)
                                .font(.system(size: 48, weight: .bold, design: .rounded))
                            Text(hero.subline)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(deltaColor)
                        } else {
                            Text("--")
                                .font(.system(size: 48, weight: .bold, design: .rounded))
                                .foregroundStyle(.secondary)
                            Text("No temperature reading for today")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else if metric.isDailyEvent {
                        let hero = LoadHero.make(dayISOs: history.map(\.dayISO), values: allValues,
                                                 format: { metric.formatValue($0) })
                        Text(hero.value)
                            .font(.system(size: 48, weight: .bold, design: .rounded))
                            .foregroundStyle(hero.value == "—" ? .secondary : .primary)
                        if let caption = hero.caption {
                            Text(caption)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    } else if let t = todayValue {
                        Text(metric.formatValue(t))
                            .font(.system(size: 48, weight: .bold, design: .rounded))

                        if let d = delta {
                            let dStr = display?.deltaLine ?? MetricDetailText.deltaLine(metric: metric, delta: d)
                            Text(dStr)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(deltaColor)
                        }
                    } else {
                        Text("--")
                            .font(.system(size: 48, weight: .bold, design: .rounded))
                            .foregroundStyle(.secondary)
                        Text("No data for today")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 4)
                }

                // MARK: 28-day chart
                VStack(alignment: .leading, spacing: 8) {
                    Text("28-day history")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    if metric.isDailyEvent {
                        DayBars(values: chartValues, height: 100,
                                accessibilityLabel: "\(metric.title), last \(chartValues.count) days, bars are sessions, rest days empty")
                    } else {
                    ZStack(alignment: .topLeading) {
                        Sparkline(
                            values: chartValues,
                            lineWidth: 2.5,
                            height: 100,
                            showDot: true,
                            showRangeBand: false,
                            minSpan: chartSpan,
                            pointDots: true,
                            accessibilityLabel: DaySeries.accessibilityLabel(
                                name: metric.title, days: chartValues.count,
                                latest: chartValues.last(where: { $0 != nil }).flatMap { $0 }.map { metric.formatValue($0) })
                        )
                        .frame(height: 100)

                        // Baseline reference line, on the same y window as the sparkline
                        if let b = baseline, let w = SparklineLayout.window(present: chartValues.compactMap { $0 }, minSpan: chartSpan) {
                            let yFrac = CGFloat(SparklineLayout.y(b, lo: w.lo, hi: w.hi))

                            GeometryReader { geo in
                                Path { path in
                                    let y = yFrac * geo.size.height
                                    path.move(to: CGPoint(x: 0, y: y))
                                    path.addLine(to: CGPoint(x: geo.size.width, y: y))
                                }
                                .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                .foregroundStyle(.secondary)
                                .opacity(0.5)
                            }
                            .frame(height: 100)
                        }
                    }
                    .frame(height: 100)
                    }

                    Text(metric.isDailyEvent
                         ? DayBarsText.caption(days: chartValues.count, endISO: history.last?.dayISO)
                         : DaySeries.caption(days: chartValues.count, endISO: history.last?.dayISO))
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if let b = baseline {
                        HStack {
                            Circle()
                                .fill(Color.secondary.opacity(0.4))
                                .frame(width: 6, height: 6)
                            Text("\(baselineCellLabel): \(metric.formatValue(b))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.systemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.black.opacity(0.06), lineWidth: 1)
                )

                // MARK: Stats grid
                VStack(alignment: .leading, spacing: 8) {
                    Text("Statistics")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        StatCell(label: metric.isDailyEvent ? "Avg per session (prior 7 days)" : "7-day avg (prior 7 days)",
                                 value: stats.sevenDayAvg.map { metric.formatValue($0) } ?? "—",
                                 note: countNote(stats.sevenDayN, of: 7))
                        StatCell(label: baselineCellLabel, value: baselineCellValue, note: nil)
                        StatCell(label: metric.isDailyEvent ? "28-day low session" : "28-day low",
                                 value: stats.low.map { metric.formatValue($0) } ?? "—",
                                 note: countNote(stats.rangeN, of: 28))
                        StatCell(label: metric.isDailyEvent ? "28-day high session" : "28-day high",
                                 value: stats.high.map { metric.formatValue($0) } ?? "—",
                                 note: countNote(stats.rangeN, of: 28))
                    }
                }

                // MARK: Today's context
                VStack(alignment: .leading, spacing: 8) {
                    Text("Today's context")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Text(interpretation)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.systemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.black.opacity(0.06), lineWidth: 1)
                )

                // MARK: What this measures
                VStack(alignment: .leading, spacing: 8) {
                    Text("About this metric")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Text(metric.explanation)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.systemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.black.opacity(0.06), lineWidth: 1)
                )
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(metric.title)
        .navigationBarTitleDisplayMode(.large)
    }
}

// MARK: - Stat cell

private struct StatCell: View {
    let label: String
    let value: String
    var note: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
            if let note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.systemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.black.opacity(0.06), lineWidth: 1)
        )
    }
}
