import SwiftUI

// S1 views (app target only). Display and input only; nothing here feeds scoring.

struct SelfRatingSheet: View {
    let onSelect: (MorningReadiness) -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Text("How ready do you feel to train today?")
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            Text("Today's readiness and signals appear after you answer.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 10) {
                ForEach([MorningReadiness.ready, .holdBack, .takeItEasy], id: \.self) { m in
                    Button { onSelect(m) } label: {
                        Text(m.title)
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.accentColor)
                }
            }
            Button("Skip") { onSelect(.skipped) }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            Spacer()
        }
        .padding(24)
        .interactiveDismissDisabled()
    }
}

struct SelfReportPlaceholderCard: View {
    var body: some View {
        DashboardCard(title: "Readiness", trailing: AnyView(EmptyView())) {
            Text("Answer the morning question to reveal today's readiness and signals.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

/// "How did today's session go?" for today and yesterday.
struct SessionRatingControl: View {
    let reports: [String: DailySelfReport]
    let onSelect: (String, SessionRating) -> Void

    private var todayISO: String { SelfReportGate.dayISO(Date()) }
    private var yesterdayISO: String { SelfReportGate.previousDayISO(of: todayISO) ?? todayISO }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How did today's session go?")
                .font(.subheadline.weight(.semibold))
            picker(label: "Today", dateISO: todayISO)
            picker(label: "Yesterday", dateISO: yesterdayISO)
        }
    }

    private func picker(label: String, dateISO: String) -> some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            Picker(label, selection: Binding<SessionRating?>(
                get: { reports[dateISO]?.session },
                set: { if let r = $0 { onSelect(dateISO, r) } }
            )) {
                ForEach(SessionRating.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.segmented)
        }
    }
}

#if DEBUG
extension SharedStore {
    /// One line per rated day, oldest first: rating, displayed/raw verdict, match direction, session rating.
    static func dumpSelfReportLog() {
        let reports = SelfReportStore.load()
        let log = loadVerdictLog()
        print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        print("🪞 SELF-REPORT LOG — count=\(reports.count)")
        for day in reports.keys.sorted() {
            if let r = reports[day] { print(SelfReportReveal.dumpLine(dateISO: day, report: r, log: log)) }
        }
        print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
    }
}
#endif
