import SwiftUI

// Daily-EVENT metrics (a session produces load; a rest day produces none) charted as bars, one slot per
// calendar day. A rest day is zero load, not missing data: its slot is empty, and nothing is drawn between
// sessions (a line through rest days would fragment into segments and lone dots).

/// The pure layout: per slot, the bar height as a fraction of the tallest session (nil = empty slot), and the
/// session-only reading of a load series. `nonisolated` (the app target defaults to MainActor).
nonisolated enum DayBarsLayout {

    /// A session shorter than this fraction of the tallest still gets a visible bar.
    static let minimumFraction = 0.04

    /// A day counts as a session only with a positive value; nil and 0 are both a rest day.
    static func sessions(_ values: [Double?]) -> [Double?] {
        values.map { v in (v ?? 0) > 0 ? v : nil }
    }

    /// One entry per slot: nil = empty (rest day), otherwise the height fraction in (0, 1].
    static func heights(_ values: [Double?]) -> [Double?] {
        let s = sessions(values)
        guard let top = s.compactMap({ $0 }).max(), top > 0 else { return s.map { _ in nil } }
        return s.map { v in v.map { max(minimumFraction, $0 / top) } }
    }
}

/// "28 days · Nov 8–Dec 5" plus the contract, for the chart caption of an event metric.
nonisolated enum DayBarsText {
    static func caption(days: Int, endISO: String?) -> String {
        DaySeries.caption(days: days, endISO: endISO) + " · rest days empty"
    }

    static func sessionsNote(_ n: Int) -> String { "n=\(n) session\(n == 1 ? "" : "s")" }
}

struct DayBars: View {
    let values: [Double?]
    var height: CGFloat = 100
    var accessibilityLabel: String = ""

    var body: some View {
        let heights = DayBarsLayout.heights(values)
        GeometryReader { geo in
            let n = max(1, heights.count)
            let gap: CGFloat = 2
            let w = max(1, (geo.size.width - gap * CGFloat(n - 1)) / CGFloat(n))
            ZStack(alignment: .bottomLeading) {
                // A hairline baseline so an all-rest window still reads as a chart.
                Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                HStack(alignment: .bottom, spacing: gap) {
                    ForEach(Array(heights.enumerated()), id: \.offset) { _, f in
                        if let f {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(Color.accentColor.opacity(0.85))
                                .frame(width: w, height: max(2, geo.size.height * CGFloat(f)))
                        } else {
                            Color.clear.frame(width: w, height: 1)   // rest day: an empty slot
                        }
                    }
                }
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }
}
