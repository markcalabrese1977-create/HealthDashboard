import Foundation

// App-target only. The one rule for folding a fetched day into the shared snapshot. It was written out
// twice (the UI refresh and the observer delivery) with identical logic; both now call this.

enum SnapshotMerge {

    /// - Parameters:
    ///   - snapshot: the stored snapshot.
    ///   - last: the newest fetched day.
    ///   - now: injectable clock; `snapshot.updatedAt` is stamped with it.
    static func merged(
        _ snapshot: SharedHealthSnapshot,
        with last: DailyHealthPoint,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> SharedHealthSnapshot {
        var snap = snapshot
        let snapIsToday = calendar.isDate(snap.updatedAt, inSameDayAs: now)

        // On a new day, zero load values before writing fresh ones.
        if !snapIsToday {
            snap.stepsToday = 0
            snap.activeEnergyTodayKcal = 0
            snap.exerciseMinutesToday = 0
            snap.standHoursToday = 0
            snap.workoutCountToday = 0
        }

        // RHR is live: always update.
        if let rhr = last.restingHR { snap.restingHR = Int(rhr.rounded()) }

        // HRV: locked once written today, but corrected if the value changed.
        let fetchedHRV = last.hrvMS.map { Int($0.rounded()) }
        let hrvMismatch = fetchedHRV != nil && fetchedHRV != snap.hrv
        if !snapIsToday || hrvMismatch {
            if let hrv = last.hrvMS { snap.hrv = Int(hrv.rounded()) }
        }

        // Sleep: always written on a new day; during the same day corrected only if it moved by more
        // than 5 minutes.
        let sleepMismatch: Bool = {
            guard let fetched = last.sleepHours else { return false }
            return abs(fetched - snap.sleepHours) > (5.0 / 60.0)
        }()
        if !snapIsToday || sleepMismatch {
            if let sleep = last.sleepHours { snap.sleepHours = sleep }
            if let inBed = last.sleepInBedHours { snap.sleepInBedHours = inBed }
        }

        if let steps = last.steps { snap.stepsToday = Int(steps.rounded()) }
        if let kcal = last.activeEnergyKcal { snap.activeEnergyTodayKcal = Int(kcal.rounded()) }
        if let ex = last.exerciseMinutes { snap.exerciseMinutesToday = Int(ex.rounded()) }
        if let st = last.standHours { snap.standHoursToday = st }
        if let wc = last.workoutCount { snap.workoutCountToday = Int(wc.rounded()) }
        snap.updatedAt = now
        return snap
    }
}
