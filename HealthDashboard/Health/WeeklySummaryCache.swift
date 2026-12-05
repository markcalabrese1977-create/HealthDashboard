import Foundation

// App-target only. The weekly summary evaluates ReadinessEngine once per day of the current week
// (WeeklySummary.build), so it must not run from a SwiftUI body, which re-runs on any state change.
// This caches the result and rebuilds only when an input changes: the history, the manual inputs, or
// the calendar day (the week window and the completed-days comparison both depend on today).
// WeeklySummary.build itself is unchanged and still runs with verdict-log persistence suppressed.

struct WeeklySummaryCache {

    typealias Build = ([DailyHealthPoint], ManualReadinessInputs, Date) -> WeeklySummary?

    private struct Key: Equatable {
        let history: [DailyHealthPoint]
        let manual: ManualReadinessInputs
        let dayISO: String
    }

    private var key: Key?
    private var cached: WeeklySummary?
    /// How many times the build closure has run. For tests and DEBUG measurement.
    private(set) var buildCount = 0

    mutating func summary(
        history: [DailyHealthPoint],
        manual: ManualReadinessInputs,
        today: Date = Date(),
        build: Build = { WeeklySummary.build(history: $0, manual: $1, today: $2) }
    ) -> WeeklySummary? {
        let newKey = Key(history: history, manual: manual, dayISO: LiveEvaluationPolicy.todayISO(now: today))
        if newKey == key { return cached }
        cached = build(history, manual, today)
        key = newKey
        buildCount += 1
        return cached
    }
}
