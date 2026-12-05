import Foundation

// The Sleep Quality tile's text, as one pure function so launch and post-refresh cannot differ.
// Title is constant. Value precedence: the pipeline's attached result, else the night's persisted
// composite (`DailyHealthPoint.sleepCompositeScore`), else "—". Never another metric.

extension SleepQualityVerdict {
    /// Mirrors SleepQualityEngine.verdictExcellent/Good/Fair (85/70/55). Duplicated because the
    /// engine file is not in the widget target; SleepQualityTileModelTests pins the two together.
    static func from(composite: Double) -> SleepQualityVerdict {
        switch composite {
        case 85...: return .excellent
        case 70...: return .good
        case 55...: return .fair
        default:    return .poor
        }
    }
}

nonisolated struct SleepQualityTileModel: Equatable {
    static let title = "Sleep Quality"

    let value: String
    let unit: String
    let subtitle: String

    static func make(sleepQuality: SleepQualityResult?, lastPoint: DailyHealthPoint?) -> SleepQualityTileModel {
        if let sq = sleepQuality {
            if sq == .unavailable {
                return SleepQualityTileModel(value: "—", unit: "/100", subtitle: "No sleep data to score")
            }
            return SleepQualityTileModel(value: "\(Int(sq.composite.rounded()))", unit: "/100", subtitle: sq.verdict.title)
        }
        if let composite = lastPoint?.sleepCompositeScore {
            return SleepQualityTileModel(
                value: "\(Int(composite.rounded()))",
                unit: "/100",
                subtitle: SleepQualityVerdict.from(composite: composite).title
            )
        }
        return SleepQualityTileModel(value: "—", unit: "/100", subtitle: "No score yet")
    }
}
