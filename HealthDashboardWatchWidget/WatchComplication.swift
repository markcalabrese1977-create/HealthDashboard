import WidgetKit
import SwiftUI

// Reads the same App Group cache that WatchSessionReceiver writes to whenever the
// Watch app receives a fresh applicationContext from the iPhone — so the
// complication updates automatically without any HealthKit access or computation
// of its own. Pure display, same as the Watch app itself.

private let watchAppGroupID = "group.com.calabrese.healthdashboard.watch"
private let watchPayloadCacheKey = "watchPayloadCache"

private func loadCachedPayload() -> WatchPayload? {
    guard let data = UserDefaults(suiteName: watchAppGroupID)?.data(forKey: watchPayloadCacheKey),
          let payload = try? JSONDecoder().decode(WatchPayload.self, from: data) else { return nil }
    return payload
}

struct ReadinessComplicationEntry: TimelineEntry {
    let date: Date
    let payload: WatchPayload?
}

struct ReadinessComplicationProvider: TimelineProvider {
    func placeholder(in context: Context) -> ReadinessComplicationEntry {
        ReadinessComplicationEntry(date: Date(), payload: loadCachedPayload())
    }

    func getSnapshot(in context: Context, completion: @escaping (ReadinessComplicationEntry) -> Void) {
        completion(ReadinessComplicationEntry(date: Date(), payload: loadCachedPayload()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ReadinessComplicationEntry>) -> Void) {
        let entry = ReadinessComplicationEntry(date: Date(), payload: loadCachedPayload())
        // Single entry — there's nothing to forecast since the iPhone pushes updates
        // asynchronously via WatchConnectivity whenever a refresh completes (which
        // reloads this widget's timeline directly). This policy just tells WidgetKit
        // a reasonable fallback point to ask for a redraw if no push has happened by then.
        // Plus an entry at the self-report gate hour (04:00), so the withheld state flips without a push.
        let gate = ReadinessComplicationEntry(date: SelfReportRevealRule.nextGateStart(after: entry.date),
                                              payload: entry.payload)
        let timeline = Timeline(
            entries: [entry, gate],
            policy: .after(Date().addingTimeInterval(12 * 60 * 60))
        )
        completion(timeline)
    }
}

struct WatchComplicationEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ReadinessComplicationEntry

    var body: some View {
        switch family {
        case .accessoryCircular:
            CircularComplicationView(payload: entry.payload, at: entry.date)
        case .accessoryRectangular:
            RectangularComplicationView(payload: entry.payload, at: entry.date)
        default:
            RectangularComplicationView(payload: entry.payload, at: entry.date)
        }
    }
}

private struct CircularComplicationView: View {
    let payload: WatchPayload?
    let at: Date

    private var status: ReadinessStatus { payload?.result.truth ?? .yellow }
    private var score: Int { payload?.result.totalScore ?? 0 }

    private var withheld: Bool { SelfReportRevealRule.isWithheld(todayRevealed: payload?.todayRevealed, at: at) }   // self-report gate (S1)

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            if withheld {
                Image(systemName: "iphone")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.secondary)
            } else {
                Circle()
                    .fill(WatchVerdictPalette.color(for: status))
                Text(score > 0 ? "+\(score)" : "\(score)")
                    .font(.system(size: 16, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
            }
        }
    }
}

private struct RectangularComplicationView: View {
    let payload: WatchPayload?
    let at: Date

    private var status: ReadinessStatus { payload?.result.truth ?? .yellow }
    private var score: Int { payload?.result.totalScore ?? 0 }

    private var withheld: Bool { SelfReportRevealRule.isWithheld(todayRevealed: payload?.todayRevealed, at: at) }   // self-report gate (S1)

    var body: some View {
        if withheld {
            Text("Rate on iPhone to reveal")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
        } else {
            HStack(alignment: .top, spacing: 6) {
                Circle()
                    .fill(WatchVerdictPalette.color(for: status))
                    .frame(width: 8, height: 8)
                    .padding(.top, 3)

                VStack(alignment: .leading, spacing: 1) {
                    Text(WatchVerdictPalette.verdictLabel(for: status).uppercased())
                        .font(.headline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    Text(score > 0 ? "+\(score)" : "\(score)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct WatchComplication: Widget {
    let kind: String = "WatchComplication"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ReadinessComplicationProvider()) { entry in
            WatchComplicationEntryView(entry: entry)
        }
        .configurationDisplayName("Readiness")
        .description("Today's recovery verdict and score.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    }
}

@main
struct WatchComplicationBundle: WidgetBundle {
    var body: some Widget {
        WatchComplication()
    }
}
