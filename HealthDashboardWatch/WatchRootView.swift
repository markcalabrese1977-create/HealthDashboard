import SwiftUI

struct WatchRootView: View {
    @EnvironmentObject private var receiver: WatchSessionReceiver

    var body: some View {
        Group {
            if let payload = receiver.payload {
                // Self-report gate (S1): no verdict or values until today is rated on the iPhone, from the gate
                // hour on. Re-evaluated every minute so it flips at 04:00 without a new payload.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    if SelfReportRevealRule.isWithheld(todayRevealed: payload.todayRevealed, at: context.date) {
                        RateOnPhonePlaceholder()
                            .containerBackground(.black, for: .tabView)
                    } else {
                        TabView {
                            VerdictTab(payload: payload)
                                .tag(0)

                            SignalsTab(payload: payload)
                                .tag(1)
                        }
                        .tabViewStyle(.page)
                        .containerBackground(.black, for: .tabView)
                    }
                }
            } else {
                NoDataPlaceholder()
                    .containerBackground(.black, for: .tabView)
            }
        }
    }
}

// MARK: - Colour (display-only)
// Text and tone for every engine signal come from one MetricDisplay (MetricPresentation), the same value
// the phone renders: green only where the engine awards points, orange where it deducts, grey otherwise.
// Red is reserved for a red verdict.

private func toneColor(_ tone: MetricTone) -> Color {
    switch tone {
    case .favorable:   return WatchVerdictPalette.color(for: .green)
    case .unfavorable: return WatchVerdictPalette.color(for: .yellow)   // the palette's orange
    case .neutral:     return Color.gray
    }
}

// MARK: - Tab 1: Today's verdict

private struct VerdictTab: View {
    let payload: WatchPayload

    private var result: ReadinessResult { payload.result }
    private var today: DailyHealthPoint? { payload.last7Days.first }

    private var hrvD: MetricDisplay { MetricPresentation.hrv(result: result, today: today) }
    private var rhrD: MetricDisplay { MetricPresentation.rhr(result: result, today: today) }
    private var sleepD: MetricDisplay { MetricPresentation.sleep(result: result, today: today) }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .stroke(WatchVerdictPalette.color(for: result.truth).opacity(0.25), lineWidth: 10)
                    Circle()
                        .trim(from: 0, to: 1)
                        .stroke(WatchVerdictPalette.color(for: result.truth), style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))

                    VStack(spacing: 2) {
                        Text(WatchVerdictPalette.verdictLabel(for: result.truth))
                            .font(.headline.weight(.bold))
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)

                        Text(signedScore(result.totalScore))
                            .font(.title2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 120, height: 120)
                .padding(.top, 6)

                // Engine's own recommendation strings — not reconstructed on the Watch.
                VStack(spacing: 2) {
                    Text(result.actionTitle)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.center)

                    if let reason = payload.divergenceReason {
                        Text(reason.text)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }

                    Text(result.actionMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                }
                .padding(.horizontal, 4)

                Divider()
                    .padding(.vertical, 2)

                VStack(spacing: 6) {
                    VerdictSignalRow(
                        name: "HRV",
                        value: hrvD.valueText == "—" ? "--" : "\(hrvD.valueText) ms",
                        deltaText: hrvD.percentText,
                        color: toneColor(hrvD.tone)
                    )
                    VerdictSignalRow(
                        name: "RHR",
                        value: rhrD.valueText == "—" ? "--" : rhrD.valueText,
                        deltaText: rhrD.deltaWithUnit,
                        color: toneColor(rhrD.tone)
                    )
                    VerdictSignalRow(
                        name: "Sleep",
                        value: sleepD.valueText == "—" ? "--" : sleepD.valueText,
                        deltaText: sleepD.deltaWithUnit,
                        color: toneColor(sleepD.tone)
                    )
                }

                Text("Updated \(payload.updatedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
    }

    private func signedScore(_ v: Int) -> String {
        v > 0 ? "+\(v)" : "\(v)"
    }
}

private struct VerdictSignalRow: View {
    let name: String
    let value: String
    let deltaText: String?
    let color: Color

    var body: some View {
        HStack {
            Text(name)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)

            Spacer(minLength: 0)

            Text(value)
                .font(.caption.weight(.semibold))
                .monospacedDigit()

            Spacer(minLength: 0)

            Text(deltaText ?? "--")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(color)
                .frame(width: 64, alignment: .trailing)
        }
    }
}

// MARK: - Tab 2: Signal tiles

private struct SignalsTab: View {
    let payload: WatchPayload

    private var today: DailyHealthPoint? { payload.last7Days.first }
    private var result: ReadinessResult { payload.result }

    // Sleep Quality composite (Phase 5) rides along on the payload's ReadinessResult;
    // the Watch no longer recomputes the raw efficiency ratio. Nil ⇒ no composite this
    // push (pre-first-fetch or an unstaged .unavailable night) ⇒ tile shows no secondary.
    private var sleepQualityText: String? {
        guard let sq = result.sleepQuality, sq != .unavailable else { return nil }
        return "Qual \(Int(sq.composite.rounded()))"
    }

    private var hrvD: MetricDisplay { MetricPresentation.hrv(result: result, today: today) }
    private var rhrD: MetricDisplay { MetricPresentation.rhr(result: result, today: today) }
    private var rrD: MetricDisplay { MetricPresentation.respRate(result: result, today: today) }
    private var tempD: MetricDisplay { MetricPresentation.wristTemp(result: result, today: today) }
    private var sleepD: MetricDisplay { MetricPresentation.sleep(result: result, today: today) }

    private let compactColumns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                LazyVGrid(columns: compactColumns, spacing: 8) {
                    SignalTile(name: "HRV", value: hrvD.valueText.dashed, unit: hrvD.tileUnit,
                               deltaText: hrvD.deltaWithUnit, color: toneColor(hrvD.tone))
                    SignalTile(name: "RHR", value: rhrD.valueText.dashed, unit: rhrD.tileUnit,
                               deltaText: rhrD.deltaWithUnit, color: toneColor(rhrD.tone))
                    SignalTile(name: "Resp Rate", value: rrD.valueText.dashed, unit: rrD.tileUnit,
                               deltaText: rrD.deltaWithUnit, color: toneColor(rrD.tone))
                    SignalTile(name: "Wrist Temp", value: tempD.valueText.dashed, unit: tempD.tileUnit,
                               deltaText: tempD.deltaWithUnit, color: toneColor(tempD.tone))
                }

                SignalTile(
                    name: "Sleep",
                    value: sleepD.valueText.dashed,
                    unit: "",
                    secondaryValue: sleepQualityText,
                    deltaText: sleepD.deltaWithUnit,
                    color: toneColor(sleepD.tone),
                    fullWidth: true
                )

                // Loads are not scored against a baseline: value only, neutral.
                if let ml = today?.mechanicalLoad, ml > 0 {
                    SignalTile(name: "Mechanical Load", value: MetricPresentation.strengthLoad(today: today).valueText,
                               unit: "", deltaText: nil, color: toneColor(.neutral), fullWidth: true)
                }

                if let trimp = today?.dailyTrimp, trimp > 0 {
                    SignalTile(name: "TRIMP", value: MetricPresentation.trainingLoad(today: today).valueText,
                               unit: "", deltaText: nil, color: toneColor(.neutral), fullWidth: true)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
        }
    }
}

private struct SignalTile: View {
    let name: String
    let value: String
    let unit: String
    var secondaryValue: String? = nil
    let deltaText: String?
    let color: Color
    var fullWidth: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                if !unit.isEmpty {
                    Text(unit)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if let secondaryValue {
                Text(secondaryValue)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let deltaText {
                HStack {
                    Spacer()
                    DeltaBadge(text: deltaText, color: color)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.08))
        )
        .overlay(alignment: .topLeading) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .padding(6)
        }
    }
}

private struct DeltaBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(color.opacity(0.18))
            )
    }
}

// MARK: - Withheld placeholder (today not yet rated on the iPhone)

private struct RateOnPhonePlaceholder: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "iphone")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)

            Text("Rate on iPhone to reveal")
                .font(.footnote.weight(.semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

// MARK: - No-data placeholder (before the Watch has ever received a payload)

private struct NoDataPlaceholder: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "applewatch.radiowaves.left.and.right")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)

            Text("Open HealthDashboard on iPhone to sync")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

private extension String {
    /// "—" from MetricPresentation is "--" on the small Watch face.
    var dashed: String { self == "—" ? "--" : self }
}
