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
