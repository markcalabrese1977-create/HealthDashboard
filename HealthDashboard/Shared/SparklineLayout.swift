import Foundation

// Pure geometry for Sparkline, so the contract is testable: x by slot (calendar day), the line breaks at
// nil slots, and the y window is never narrower than a metric's minimum span.
nonisolated enum SparklineGaps {
    case breakLine      // recovery metrics: a missing day is a gap in the line
    case bridge         // sparse series (body weigh-ins): connect across the gap
}

nonisolated struct SparklineLayout: Equatable {
    struct Pt: Equatable { let x: Double; let y: Double }   // 0...1, y = 0 is the top

    let segments: [[Pt]]        // one per contiguous run; a one-point segment is drawn as a dot
    let last: Pt?               // most recent present slot
    let lo: Double              // data value at y = 1 (bottom)
    let hi: Double              // data value at y = 0 (top)
    let band: (top: Double, bottom: Double)   // y of the data's max and min

    static func == (a: SparklineLayout, b: SparklineLayout) -> Bool {
        a.segments == b.segments && a.last == b.last && a.lo == b.lo && a.hi == b.hi
    }

    /// The y window: the data's range, widened symmetrically about its midpoint to `minSpan` when narrower.
    static func window(present: [Double], minSpan: Double?) -> (lo: Double, hi: Double)? {
        guard let mn = present.min(), let mx = present.max() else { return nil }
        let range = max(mx - mn, 0.0001)
        if let minSpan, range < minSpan {
            let mid = (mn + mx) / 2
            return (mid - minSpan / 2, mid + minSpan / 2)
        }
        return (mn, mn + range)
    }

    static func y(_ v: Double, lo: Double, hi: Double) -> Double { 1 - (v - lo) / (hi - lo) }

    /// nil when fewer than two slots are present (the view draws a placeholder).
    static func make(values: [Double?], minSpan: Double?, gaps: SparklineGaps) -> SparklineLayout? {
        let present = values.compactMap { $0 }
        guard present.count >= 2, let w = window(present: present, minSpan: minSpan) else { return nil }
        let n = values.count
        func x(_ i: Int) -> Double { n <= 1 ? 0 : Double(i) / Double(n - 1) }

        var segments: [[Pt]] = []
        var current: [Pt] = []
        var lastPt: Pt?
        for (i, v) in values.enumerated() {
            guard let v else {
                if gaps == .breakLine, !current.isEmpty { segments.append(current); current = [] }
                continue
            }
            let p = Pt(x: x(i), y: y(v, lo: w.lo, hi: w.hi))
            current.append(p)
            lastPt = p
        }
        if !current.isEmpty { segments.append(current) }

        let mn = present.min()!, mx = present.max()!
        return SparklineLayout(segments: segments, last: lastPt, lo: w.lo, hi: w.hi,
                               band: (top: y(mx, lo: w.lo, hi: w.hi), bottom: y(mn, lo: w.lo, hi: w.hi)))
    }
}
