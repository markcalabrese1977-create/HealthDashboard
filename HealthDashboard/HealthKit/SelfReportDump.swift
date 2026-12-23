import Foundation

// App target only (HealthKit folder): the dump reads the effort cache, which the widget does not build.

#if DEBUG
extension SharedStore {
    /// One line per day, oldest first: the morning rating and verdicts (rated days), then that day's workouts
    /// (type, effort, source from the effort cache), the day's mechanical load, and that load against the
    /// median of the prior days that had load. No derived quality score.
    static func dumpSelfReportLog() {
        let reports = SelfReportStore.load()
        let log = loadVerdictLog()
        let effort = WorkoutEffortCache.load()
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let loadsByDate = MechanicalLoadReader.readRange(from: cal.date(byAdding: .day, value: -(NarrowFetchPolicy.windowDays - 1), to: today)!, to: today)
        let loads = Dictionary(uniqueKeysWithValues: loadsByDate.map { (NarrowFetchPolicy.isoDay($0.key, calendar: cal), $0.value) })
        let workoutsByDay = Dictionary(grouping: effort.entries.values, by: \.dayISO)
        let days = Set(reports.keys).union(workoutsByDay.keys).union(loads.keys).sorted()
        print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        let writes = loadVerdictWriteHistory()
        // Settle can create a report before the rating, so count rated (or skipped) days only.
        print("🪞 SELF-REPORT LOG — rated=\(reports.values.filter { $0.morningReadiness != nil }.count) days=\(days.count) cachedWorkouts=\(effort.entries.count)")
        print(loadScoringNote(field: "revealedTotal", log: log))   // F-54: revealedTotal changes meaning from that day
        for day in days {
            let sessions = WorkoutEffortDump.text(workouts: workoutsByDay[day] ?? [],
                                                  load: DayLoadContext.compute(dayISO: day, loads: loads))
            print(SelfReportReveal.dumpLine(dateISO: day, report: reports[day] ?? DailySelfReport(), log: log, sessions: sessions,
                                            writes: writes))
        }
        print("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
    }
}
#endif
