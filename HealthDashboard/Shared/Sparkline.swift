import SwiftUI

// Shared sparkline contract (tiles, Trends, detail, widget): values are slot-per-calendar-day, the line
// breaks at nil slots (no compression), and the y window is at least `minSpan` wide so a wobble does not
// fill the chart. Geometry lives in SparklineLayout.
struct Sparkline: View {
    let values: [Double?]          // one slot per calendar day (see DaySeries); nil = no reading
    let lineWidth: CGFloat
    let height: CGFloat
    let showDot: Bool
    let showRangeBand: Bool
    let dotSize: CGFloat
    let minSpan: Double?
    let gaps: SparklineGaps
    let pointDots: Bool
    let accessibilityText: String?

    /// F-63: with `pointDots`, every night gets a dot once the series has a missing night, so a gap and a
    /// lone reading read as such. A series with no missing night keeps the plain line.
    static func drawsPointDots(_ requested: Bool, values: [Double?]) -> Bool {
        requested && values.contains { $0 == nil }
    }

    init(
        values: [Double?],
        lineWidth: CGFloat = 2,
        height: CGFloat = 18,
        showDot: Bool = true,
        showRangeBand: Bool = true,
        dotSize: CGFloat = 5,
        minSpan: Double? = nil,
        gaps: SparklineGaps = .breakLine,
        pointDots: Bool = false,
        accessibilityLabel: String? = nil
    ) {
        self.values = values
        self.lineWidth = lineWidth
        self.height = height
        self.showDot = showDot
        self.showRangeBand = showRangeBand
        self.dotSize = dotSize
        self.minSpan = minSpan
        self.gaps = gaps
        self.pointDots = pointDots
        self.accessibilityText = accessibilityLabel
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            if let layout = SparklineLayout.make(values: values, minSpan: minSpan, gaps: gaps) {
                ZStack {
                    // Range band (data min..max) across the full width
                    if showRangeBand {
                        let bandHeight = max(abs(layout.band.bottom - layout.band.top) * Double(h), 2)
                        RoundedRectangle(cornerRadius: 3)
                            .frame(width: w, height: bandHeight)
                            .position(x: w / 2, y: CGFloat(min(layout.band.top, layout.band.bottom)) * h + bandHeight / 2)
                            .foregroundStyle(.primary)
                            .opacity(0.12)
                    }

                    // Line: one path per contiguous run; a lone point is a dot
                    Path { path in
                        for seg in layout.segments where seg.count >= 2 {
                            path.move(to: CGPoint(x: seg[0].x * w, y: seg[0].y * h))
                            for p in seg.dropFirst() { path.addLine(to: CGPoint(x: p.x * w, y: p.y * h)) }
                        }
                    }
                    .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(.primary)
                    .opacity(0.9)

                    if Self.drawsPointDots(pointDots, values: values) {
                        ForEach(Array(layout.segments.filter { $0.count >= 2 }.joined().enumerated()), id: \.offset) { _, p in
                            Circle()
                                .frame(width: lineWidth * 1.6, height: lineWidth * 1.6)
                                .position(x: p.x * w, y: p.y * h)
                                .foregroundStyle(.primary)
                                .opacity(0.9)
                        }
                    }

                    ForEach(Array(layout.segments.enumerated()), id: \.offset) { _, seg in
                        if seg.count == 1, let p = seg.first {
                            Circle()
                                .frame(width: lineWidth * 1.6, height: lineWidth * 1.6)
                                .position(x: p.x * w, y: p.y * h)
                                .foregroundStyle(.primary)
                                .opacity(0.9)
                        }
                    }

                    // Dot on the most recent present slot
                    if showDot, let last = layout.last {
                        Circle()
                            .frame(width: dotSize, height: dotSize)
                            .position(x: last.x * w, y: last.y * h)
                            .foregroundStyle(.primary)
                    }
                }
            } else {
                // Fewer than 2 readings: a subtle placeholder dash
                RoundedRectangle(cornerRadius: 2)
                    .frame(height: 2)
                    .foregroundStyle(.secondary)
                    .opacity(0.35)
                    .frame(width: w, height: h, alignment: .center)
            }
        }
        .frame(height: height)
        .modifier(SparklineAccessibility(label: accessibilityText))
    }
}

private struct SparklineAccessibility: ViewModifier {
    let label: String?
    func body(content: Content) -> some View {
        if let label {
            content.accessibilityElement(children: .ignore).accessibilityLabel(label)
        } else {
            content.accessibilityHidden(true)
        }
    }
}
