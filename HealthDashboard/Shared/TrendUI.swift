import SwiftUI

// MARK: - Trend Sparkline (safe for @ViewBuilder)

struct HDTrendSparkline: View {
    let values: [Double?]
    var minSpan: Double? = nil
    var accessibilityLabel: String? = nil

    var body: some View {
        // Same drawing contract as every other sparkline (Sparkline.swift): slot per calendar day,
        // breaks at nil, minimum y-span. Only the rounded backing differs.
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
            Sparkline(values: values, lineWidth: 2, height: 20, showDot: true, showRangeBand: false,
                      dotSize: 6, minSpan: minSpan, accessibilityLabel: accessibilityLabel)
                .padding(.horizontal, 5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Trend math helpers

func hdMedian(_ xs: [Double]) -> Double? {
    let s = xs.sorted()
    guard !s.isEmpty else { return nil }
    if s.count % 2 == 1 { return s[s.count / 2] }
    let a = s[(s.count / 2) - 1]
    let b = s[s.count / 2]
    return (a + b) / 2.0
}
