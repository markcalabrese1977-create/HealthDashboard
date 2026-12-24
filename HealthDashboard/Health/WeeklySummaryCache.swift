import Foundation

// App-target only. Builds the weekly summary once per change of its inputs, so it never runs from a
// SwiftUI body (which re-runs on any state change). Past days come from the verdict log and today from
// the live result (WeeklyVerdicts); the engine does not run.

struct WeeklySummaryCache {

    typealias Build = ([DailyHealthPoint], WeeklyVerdictInput, Date) -> WeeklySummary?

    /// Key for the log-based build: the history (metrics, narrative, load comparison), the week's own
    /// verdict records, today's live truth, and the week start (which also moves with the calendar day).
    private struct LogKey: Equatable {
        let history: [DailyHealthPoint]
        let records: [DailyVerdictRecord]
        let todayTruth: ReadinessStatus?
        let hasRecordBeforeWindow: Bool
        let weekStartISO: String
        let dayISO: String
    }

    private var logKey: LogKey?
    private var cached: WeeklySummary?
    /// How many times the build closure has run. For tests and DEBUG measurement.
    private(set) var buildCount = 0

    /// `build` is the test seam.
    mutating func summary(
        history: [DailyHealthPoint],
        verdicts: WeeklyVerdictInput,
        today: Date = Date(),
        build: Build = { WeeklySummary.build(history: $0, verdicts: $1, today: $2) }
    ) -> WeeklySummary? {
        let weekStart = WeeklyVerdicts.weekStartISO(today: today)
        let relevant = WeeklyVerdictInput(
            records: WeeklyVerdicts.relevant(records: verdicts.records, weekStartISO: weekStart),
            todayTruth: verdicts.todayTruth,
            hasRecordBeforeWindow: verdicts.hasRecordBeforeWindow
                || WeeklyVerdicts.hasRecordBeforeWindow(records: verdicts.records, weekStartISO: weekStart))
        let newKey = LogKey(history: history, records: relevant.records, todayTruth: relevant.todayTruth,
                            hasRecordBeforeWindow: relevant.hasRecordBeforeWindow, weekStartISO: weekStart, dayISO: LiveEvaluationPolicy.todayISO(now: today))
        if newKey == logKey { return cached }
        cached = build(history, relevant, today)
        logKey = newKey
        buildCount += 1
        return cached
    }
}
