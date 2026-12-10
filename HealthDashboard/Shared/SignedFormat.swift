import Foundation

// One place for signed delta formatting, so no surface can drop a minus sign or print "-0.0".
// Pure and `nonisolated` (the app target defaults to MainActor).
nonisolated enum SignedFormat {

    /// U+2212, the typographic minus. Used for every negative delta.
    static let minus = "\u{2212}"

    /// Signed fixed-decimal number. Rounds first: a value that rounds to zero prints unsigned
    /// ("0", "0.0"), never "-0" or "+0.0".
    static func number(_ v: Double, decimals: Int) -> String {
        let magnitude = String(format: "%.\(decimals)f", abs(v))
        if (Double(magnitude) ?? 0) == 0 { return magnitude }
        return (v < 0 ? minus : "+") + magnitude
    }

    /// Whole minutes with carry (59.6 min rounds to 1h 0m, not "0h 60m").
    private static func hm(_ hours: Double) -> (h: Int, m: Int) {
        let total = Int((abs(hours) * 60).rounded())
        return (total / 60, total % 60)
    }

    /// Unsigned duration, minutes rounded: 8.25 -> "8h 15m".
    static func duration(_ hours: Double) -> String {
        let (h, m) = hm(hours)
        return "\(h)h \(m)m"
    }

    /// Signed duration delta, minutes rounded: -0.5 -> "−0h 30m"; a delta under 30 s prints "0h 0m".
    static func durationDelta(_ hours: Double) -> String {
        let (h, m) = hm(hours)
        let body = "\(h)h \(m)m"
        if h == 0 && m == 0 { return body }
        return (hours < 0 ? minus : "+") + body
    }
}
