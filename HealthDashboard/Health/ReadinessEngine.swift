import Foundation

enum ReadinessEngine {

    #if DEBUG
    private static var engineRunCount = 0
    #endif

    // Shared guard-and-clamp computation used by evaluate() and HealthMetric.values(from:).
    // Guards: both values present, meaningful magnitude, gap ≥ 5 min, and the gap NOT explained by recorded
    // awake time ≤ 2 h (F-62: (inBed − asleep) − awake/60; nil awake counts as none, the rule before F-62).
    // Returns nil when any guard fails; caller treats nil as "no data for this night."
    static func efficiency(asleep: Double?, inBed: Double?, awakeMinutes: Double? = nil) -> Double? {
        guard let a = asleep, let b = inBed else { return nil }
        guard a >= ReadinessTuning.effMinAsleepHours, b >= ReadinessTuning.effMinInBedHours else { return nil }
        let minGapHours = ReadinessTuning.effMinGapHours   // ~5 minutes
        guard b >= a + minGapHours else { return nil }
        let maxGapHours = ReadinessTuning.effMaxGapHours
        guard (b - a) - (awakeMinutes ?? 0) / 60.0 <= maxGapHours else { return nil }
        let e = a / b
        return max(0.0, min(ReadinessTuning.effClampMax, e))
    }

    // MARK: - R1 temp corroboration helpers

    /// Whole days since the Unix epoch for a "yyyy-MM-dd" string (UTC, so DST cannot shift it); nil if malformed.
    private static func dayNumber(_ iso: String) -> Int? {
        let p = iso.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard let d = cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { return nil }
        return Int((d.timeIntervalSince1970 / 86_400).rounded())
    }

    /// True when the last `tempSustainDays` history entries are calendar-consecutive days, each with a temp
    /// reading at or above `tempWatchMagnitudeC` over the median of its own prior (up to 28) days.
    /// A missing day or a missing reading breaks the run.
    private static func tempSustained(_ full: [DailyHealthPoint]) -> Bool {
        let n = ReadinessTuning.tempSustainDays
        guard full.count >= n else { return false }
        var prevDay: Int?
        for k in (full.count - n)..<full.count {
            guard let day = dayNumber(full[k].dayISO), let cur = full[k].wristTempDeltaC else { return false }
            if let prevDay, day != prevDay + 1 { return false }
            prevDay = day
            let prior = full[max(0, k - ReadinessTuning.baselineMaxDays)..<k].compactMap { $0.wristTempDeltaC }.sorted()
            guard prior.count >= ReadinessTuning.tempBaselineMinSamples else { return false }
            let mid = prior.count / 2
            let base = prior.count % 2 == 1 ? prior[mid] : (prior[mid - 1] + prior[mid]) / 2.0
            if cur - base < ReadinessTuning.tempWatchMagnitudeC { return false }
        }
        return true
    }

    /// True when the verdict log has a sick record on any of the `tempSickCorroborationDays` days before
    /// `dayISO` (the evaluated history day, not the wall clock).
    private static func sickInLog(before dayISO: String?) -> Bool {
        guard let dayISO, let anchor = dayNumber(dayISO) else { return false }
        let window = (anchor - ReadinessTuning.tempSickCorroborationDays)...(anchor - 1)
        return SharedStore.loadVerdictLog().contains { rec in
            rec.sick && (dayNumber(rec.dateISO).map(window.contains) ?? false)
        }
    }

    static func evaluate(history: [DailyHealthPoint], manual: ManualReadinessInputs) -> ReadinessResult {

        #if DEBUG
        engineRunCount += 1
        print("🔢 Engine run #\(engineRunCount)")
        print("🔬 ReadinessEngine v2: signal-weighted scoring (HRV cap -1, Eff cap -1, Sleep +1 above base, convergence bonus at count≥3)")
        #endif

        // We keep UI at 7 days, but engine can use more history for baselines/trends.
        // Expect history oldest -> newest.
        let full = history
        let today = full.last
        
        #if DEBUG
        func fmtOpt(_ x: Double?) -> String {
            guard let x else { return "nil" }
            return String(format: "%.2f", x)
        }

        let last7 = Array(full.suffix(7))

        let rhrSeries7 = last7.map { "\($0.dayISO):\(fmtOpt($0.restingHR))" }.joined(separator: " | ")
        let hrvSeries7 = last7.map { "\($0.dayISO):\(fmtOpt($0.hrvMS))" }.joined(separator: " | ")
        let sleepSeries7 = last7.map { "\($0.dayISO):\(fmtOpt($0.sleepHours))/\(fmtOpt($0.sleepInBedHours))" }.joined(separator: " | ")

        print("🧾 Engine history count=\(full.count) (showing last7)")
        print("🧾 RHR last7  -> \(rhrSeries7)")
        print("🧾 HRV last7  -> \(hrvSeries7)")
        print("🧾 Sleep last7 (asleep/inbed) -> \(sleepSeries7)")
        #endif

        // MARK: - Helpers
        func median(_ xs: [Double]) -> Double? {
            let s = xs.sorted()
            guard !s.isEmpty else { return nil }
            if s.count % 2 == 1 { return s[s.count / 2] }
            return (s[(s.count / 2) - 1] + s[s.count / 2]) / 2.0
        }

        func pctDelta(current: Double, base: Double) -> Double {
            (current - base) / base
        }

        func clamp(_ x: Int, _ lo: Int, _ hi: Int) -> Int {
            max(lo, min(hi, x))
        }

        // MARK: - Baseline window (prefer up to 28 days, exclude today)
        // If you only have 7, it behaves like before.
        let maxBaselineDays = ReadinessTuning.baselineMaxDays
        let baselineSlice: [DailyHealthPoint] = {
            guard full.count >= 2 else { return full }
            let withoutToday = Array(full.dropLast())
            if withoutToday.count <= maxBaselineDays { return withoutToday }
            return Array(withoutToday.suffix(maxBaselineDays))
        }()

        // MARK: - Baselines (median)
        let rhrBase = median(
            baselineSlice
                .compactMap { $0.restingHR }
                .filter { $0 >= ReadinessTuning.rhrPlausibleMin && $0 <= ReadinessTuning.rhrPlausibleMax }
        )
        let hrvBase = median(
            baselineSlice
                .compactMap { $0.hrvMS }
                .filter { $0 >= ReadinessTuning.hrvPlausibleMin && $0 <= ReadinessTuning.hrvPlausibleMax }
        )
        let sleepBase = median(baselineSlice.compactMap { $0.sleepHours })
        let spo2Base  = median(baselineSlice.compactMap { $0.spo2Pct })

        // Wrist temp: stored as absolute °C in history, so compute delta vs baseline median.
        let tempSeries = baselineSlice.compactMap { $0.wristTempDeltaC }
        let tempBase = tempSeries.count >= ReadinessTuning.tempBaselineMinSamples ? median(tempSeries) : nil

        // Respiratory rate baseline (sleep RR)
        let rrBase = median(baselineSlice.compactMap { $0.respiratoryRate })

        // Sleep target: a stated need, not a rolling median (sleepBase is debug output only).
        let sleepTarget = ReadinessTuning.sleepNeedHours

        let effBase = median(
            baselineSlice.compactMap { ReadinessEngine.efficiency(asleep: $0.sleepHours, inBed: $0.sleepInBedHours, awakeMinutes: $0.sleepAwakeMinutes) }
        )


        // MARK: - Recovery scoring
        var flags: [String] = []

        var hrvScore = 0
        var rhrScore = 0
        var sleepScore = 0
        var sleepEffOldRule = 0   // S3: what the retired efficiency score would have been; logged, never summed
        var tempScore = 0
        var spo2Score = 0
        var rrScore = 0

        // TIER 3: Lower confidence — optical PPG, single-day noise significant
        // HRV earns authority through multi-day trend (hrvConcern), not single reading
        // Single-day negative score capped at -1
        // HRV score (vs baseline median; cap upside)
        if let cur = today?.hrvMS,
           cur >= ReadinessTuning.hrvPlausibleMin, cur <= ReadinessTuning.hrvPlausibleMax,
           let base = hrvBase, base > 0 {
            let d = pctDelta(current: cur, base: base)
            switch d {
            case ReadinessTuning.hrvBandNeutralLow...ReadinessTuning.hrvBandNeutralHigh:
                hrvScore = 0
            case ReadinessTuning.hrvBandMinus1Floor...ReadinessTuning.hrvBandNeutralLow:
                hrvScore = -1
            case ReadinessTuning.hrvBandMinus2Floor...ReadinessTuning.hrvBandMinus1Floor:
                hrvScore = -2
            case ..<ReadinessTuning.hrvBandMinus2Floor:
                hrvScore = -3
            case ReadinessTuning.hrvBandNeutralHigh...ReadinessTuning.hrvBandPlus1Ceiling:
                hrvScore = +1
            default:
                hrvScore = +2
            }

            // Tier 3 demotion: cap single-day negative contribution at -1.
            if hrvScore < ReadinessTuning.hrvSingleDayFloor { hrvScore = ReadinessTuning.hrvSingleDayFloor }

            if hrvScore < 0 { flags.append("HRV ↓") }
        }

        // RHR score (absolute bpm deviation; cap upside)
        // RHR score (only if plausible)
        if let cur = today?.restingHR,
           cur >= ReadinessTuning.rhrPlausibleMin, cur <= ReadinessTuning.rhrPlausibleMax,
           let base = rhrBase {

            let d = cur - base
            // Tightened now that RHR is sleep-window-derived (observed range: 3 bpm over
            // 4 nights) rather than Apple's all-day signal (could swing 14 bpm/day from noise).
            if abs(d) <= ReadinessTuning.rhrBandNeutralBpm { rhrScore = 0 }
            else if d > ReadinessTuning.rhrBandNeutralBpm && d <= ReadinessTuning.rhrBand1Bpm { rhrScore = -1 }
            else if d > ReadinessTuning.rhrBand1Bpm && d <= ReadinessTuning.rhrBand2Bpm { rhrScore = -2 }
            else if d > ReadinessTuning.rhrBand2Bpm { rhrScore = -3 }
            else if d < -ReadinessTuning.rhrBandNeutralBpm && d >= -ReadinessTuning.rhrBand1Bpm { rhrScore = +1 }
            else if d < -ReadinessTuning.rhrBand1Bpm { rhrScore = +2 }

            if rhrScore < 0 { flags.append("RHR ↑") }
        }

        // TIER 1: High confidence — best-validated signal in the engine
        // PSG-calibrated; duration reliable even when staging is uncertain
        // Duration scores 0 or negative only (S3 removed the +1 promotion).
        // Sleep duration score (asleep hours vs target)
        if let cur = today?.sleepHours {
            let short = sleepTarget - cur
            if short <= ReadinessTuning.sleepNoPenaltyMaxShortHours { sleepScore = 0 }
            else if short <= ReadinessTuning.sleepMinus1MaxShortHours { sleepScore = -1 }
            else if short <= ReadinessTuning.sleepMinus2MaxShortHours { sleepScore = -2 }
            else { sleepScore = -3 }

            // S3: no promotion for long sleep. Over 8.5 h is a weekend habit (70% Fri/Sat) with HRV +1.2%.

            if sleepScore < 0 { flags.append("Sleep ↓") }
        }

        // S3: the efficiency SCORE is retired (no relation to HRV, RHR or wrist temp over 325 nights; the
        // 8/26 composite result agrees). The measurement stays (effCur/effBase/effDelta, tile, detail).
        // `sleepEffOldRule` is the score the old rule would have given. It is logged in signalScores.sleepEff
        // with effScored = false so the change can be reviewed later (gate: S3 live review). It does not
        // enter recoveryScore, flags, drivers, confidence, clusters or push permission.
        if let effCur = ReadinessEngine.efficiency(asleep: today?.sleepHours, inBed: today?.sleepInBedHours, awakeMinutes: today?.sleepAwakeMinutes),
           let base = effBase {
            let d = effCur - base
            // Keep this conservative: we only penalize obvious deterioration.
            // Example baseline 0.92 -> 0.84 is meaningful.
            // Sleep efficiency is useful, but it is noisy.
            // Treat it as a supporting signal unless the drop is clearly large.
            sleepEffOldRule = d >= ReadinessTuning.effScorePenaltyDrop ? 0 : -1
        }

        // Cluster flags the temp corroboration reads. Hoisted from the cluster block below, unchanged:
        // they depend only on the baselines and today's readings, not on any score.
        // Tightened from 4.0 to 3.0 bpm now that RHR is sleep-window-derived — the cleaner
        // signal makes smaller deviations meaningful. NOTE: stored in DailyVerdictRecord
        // under the unchanged field name `rhrUp4` (verdict log schema is not being touched).
        let rhrUp3: Bool = {
            guard let cur = today?.restingHR,
                  cur >= ReadinessTuning.rhrPlausibleMin, cur <= ReadinessTuning.rhrPlausibleMax,
                  let base = rhrBase else { return false }
            return (cur - base) >= ReadinessTuning.rhrUpClusterBpm
        }()

        // 2-day trailing average prevents a single noisy night from firing the cluster flag.
        // Nightly RR jitters ±0.5 br/min; a one-day spike at threshold is indistinguishable
        // from noise. rrScore (aggregate) still reads today's single sample — only this binary
        // cluster flag uses the smoothed input.
        let rrUp10: Bool = {
            guard let base = rrBase else { return false }
            let recentRR = Array(full.suffix(ReadinessTuning.rrSmoothingDays)).compactMap { $0.respiratoryRate }
            guard !recentRR.isEmpty else { return false }
            let avg = recentRR.reduce(0, +) / Double(recentRR.count)
            return (avg - base) >= ReadinessTuning.rrUpClusterDelta
        }()

        // Wrist temp (delta vs baseline). RAW score and flag first; R1 then decides whether they count.
        var rawTempScore = 0
        let tempDeltaNow: Double? = {
            guard let cur = today?.wristTempDeltaC, let base = tempBase else { return nil }
            return cur - base
        }()
        if let d = tempDeltaNow {
            if abs(d) <= ReadinessTuning.tempBandNeutral { rawTempScore = 0 }
            else if d > ReadinessTuning.tempBandNeutral && d <= ReadinessTuning.tempBand1 { rawTempScore = -1 }
            else if d > ReadinessTuning.tempBand1 && d <= ReadinessTuning.tempBand2 { rawTempScore = -2 }
            else if d > ReadinessTuning.tempBand2 { rawTempScore = -3 }
        }
        let tempUp03Raw: Bool = (tempDeltaNow ?? -Double.infinity) >= ReadinessTuning.tempUpClusterC

        // R1: temp counts only when corroborated by RHR or RR, three calendar-consecutive days at
        // >= tempWatchMagnitudeC, or sick today / in the log on the previous tempSickCorroborationDays days.
        // Elevation only: a negative delta never scores and never reaches here with a raw signal.
        // nil = no raw temp signal; false = raw signal, not corroborated (scores 0, not counted).
        let tempCorroborated: Bool? = (rawTempScore < 0 || tempUp03Raw)
            ? (rhrUp3 || rrUp10 || manual.isSick || tempSustained(full) || sickInLog(before: today?.dayISO))
            : nil
        tempScore = (tempCorroborated ?? true) ? rawTempScore : 0
        if tempScore < 0 { flags.append("Wrist Temp ↑") }
        // Watch: raw tempUp03 fired and nothing corroborated it. Smaller uncorroborated rises are silent.
        let tempWatch = tempUp03Raw && tempCorroborated == false
        if tempWatch { flags.append("Wrist Temp ↑ (watch)") }

        // SpO2 score (only if abnormal vs personal median)
        if let cur = today?.spo2Pct, let base = spo2Base {
            let delta = base - cur
            if delta <= ReadinessTuning.spo2Band1Drop { spo2Score = 0 }
            else if delta <= ReadinessTuning.spo2Band2Drop { spo2Score = -1 }
            else { spo2Score = -2 }
            if spo2Score < 0 { flags.append("SpO2 ↓") }
        }

        // Respiratory rate score (early illness/strain)
        if let cur = today?.respiratoryRate, let base = rrBase {
            let d = cur - base
            if d < ReadinessTuning.rrScoreBand1 { rrScore = 0 }
            else if d < ReadinessTuning.rrScoreBand2 { rrScore = -1 }
            else { rrScore = -2 }
            if rrScore < 0 { flags.append("Resp Rate ↑") }
        }

        // MARK: - Manual reality inputs (minimal)
        let pain = clamp(manual.painLevel, 0, ReadinessTuning.painInputMax)
        let painScore: Int = (pain <= ReadinessTuning.painBandNone) ? 0 : (pain <= ReadinessTuning.painBand1) ? -1 : (pain <= ReadinessTuning.painBand2) ? -2 : -3
        if painScore < 0 { flags.append("Pain ↑") }

        let sickScore: Int = manual.isSick ? ReadinessTuning.sickPenalty : 0
        if manual.isSick { flags.append("Sick") }

        // var: convergenceBonus (below, after clusterCount is known) mutates this
        // before `total` is assembled.
        // hrvScore is already clamped to -1 at its computation site (line 144), so no
        // secondary buffer is needed here — the clamp is the effective floor.
        var recoveryScore =
            hrvScore + rhrScore + sleepScore + tempScore + spo2Score + rrScore
            + painScore + sickScore

        let nonTempRecovery = recoveryScore - tempScore   // for the pre-R1 counterfactual below

        // MARK: - Load / Stress modifier (separate from recovery)
        // Still simple spike detector vs baseline medians.
        var loadMod = 0
        // Hoisted out of `if let t = today` so the result can carry it; same expression, same value.
        let trimpBase = median(
            baselineSlice.compactMap { $0.dailyTrimp }.filter { $0 > 0 }
        )
                if let t = today {

                    // MARK: Workout load — TRIMP-based when HR data available, energy fallback otherwise
                    var workoutLoadScore = 0

                    if let trimp = t.dailyTrimp, trimp > 0, let base = trimpBase, base > 0 {
                        let ratio = trimp / base
                        if ratio > ReadinessTuning.trimpRatioMinus3      { workoutLoadScore = -3 }
                        else if ratio > ReadinessTuning.trimpRatioMinus2 { workoutLoadScore = -2 }
                        else if ratio > ReadinessTuning.trimpRatioMinus1 { workoutLoadScore = -1 }
                    } else {
                        // Fallback: spike detector on energy or minutes
                        let workoutEnergyBase = median(baselineSlice.compactMap { $0.workoutEnergyKcal })
                        let workoutMinBase    = median(baselineSlice.compactMap { $0.workoutMinutes })
                        if let base = workoutEnergyBase, let v = t.workoutEnergyKcal, base > 0 {
                            if v > base * ReadinessTuning.energyRatioMinus2      { workoutLoadScore = -2 }
                            else if v > base * ReadinessTuning.energyRatioMinus1 { workoutLoadScore = -1 }
                        } else if let base = workoutMinBase, let v = t.workoutMinutes, base > 0 {
                            if v > max(base * ReadinessTuning.minutesRatioMinus2, base + ReadinessTuning.minutesAddMinus2)  { workoutLoadScore = -2 }
                            else if v > max(base * ReadinessTuning.minutesRatioMinus1, base + ReadinessTuning.minutesAddMinus1) { workoutLoadScore = -1 }
                        }
                    }

                    // Activity load (steps, movement — non-workout)
                    let stepsBase = median(baselineSlice.compactMap { $0.steps })
                    let moveBase  = median(baselineSlice.compactMap { $0.activeEnergyKcal })
                    let exBase    = median(baselineSlice.compactMap { $0.exerciseMinutes })

                    var highs = 0
                    if let base = stepsBase, let v = t.steps, base > 0, v > base * ReadinessTuning.activityHighRatio { highs += 1 }
                    if let base = moveBase, let v = t.activeEnergyKcal, base > 0, v > base * ReadinessTuning.activityHighRatio { highs += 1 }
                    if let base = exBase, let v = t.exerciseMinutes, base > 0, v > base * ReadinessTuning.activityHighRatio { highs += 1 }

                    let activityScore = (highs == 0) ? 0 : (highs == 1) ? -1 : -2

                    loadMod = workoutLoadScore + activityScore
                }

        // MARK: - Clustering overrides (coach logic)
        let hrvDown10: Bool = {
            guard let cur = today?.hrvMS,
                  cur >= ReadinessTuning.hrvPlausibleMin, cur <= ReadinessTuning.hrvPlausibleMax,
                  let base = hrvBase, base > 0 else { return false }
            return pctDelta(current: cur, base: base) <= ReadinessTuning.hrvDownClusterPct
        }()
        
        let hrvDownTrend: Bool = {
            let last4 = Array(full.suffix(4))
                .compactMap { $0.hrvMS }
                .filter { $0 >= ReadinessTuning.hrvPlausibleMin && $0 <= ReadinessTuning.hrvPlausibleMax }

            guard last4.count == 4 else { return false }

            let strictlyDescending =
                last4[0] > last4[1] &&
                last4[1] > last4[2] &&
                last4[2] > last4[3]

            guard strictlyDescending else { return false }

            let totalDrop = last4[0] - last4[3]
            let totalDropPct = totalDrop / last4[0]

            return totalDropPct >= ReadinessTuning.hrvTrendMinDropPct
        }()

        let sleepShort1: Bool = {
            guard let cur = today?.sleepHours else { return false }
            return cur <= (sleepTarget - ReadinessTuning.sleepShort1GapHours)
        }()

        // R1: the COUNTED flag. Raw tempUp03 is `tempUp03Raw` (logged unchanged); it counts toward
        // clusterCount, the convergence bonus and the sick force-red clause only when corroborated.
        let tempUp03 = tempUp03Raw && (tempCorroborated ?? true)

        let sleepEffLow: Bool = {
            guard let effCur = ReadinessEngine.efficiency(asleep: today?.sleepHours, inBed: today?.sleepInBedHours, awakeMinutes: today?.sleepAwakeMinutes),
                  let base = effBase else { return false }

            // S3: raw flag only, logged in DailyVerdictRecord. It no longer counts toward clusterCount, the
            // convergence bonus, forced verdicts or push permission.
            return (effCur - base) <= ReadinessTuning.sleepEffLowDrop
        }()

        let sickFlag = manual.isSick

        let hrvConcern = hrvDown10 || hrvDownTrend

        let clusterCount = [
            hrvConcern,
            rhrUp3,
            sleepShort1,
            tempUp03,
            rrUp10,
            sickFlag
        ].filter { $0 }.count

        // CHANGE 4: Multi-signal convergence bonus. Three independent noisy sensors
        // converging on the same direction carries more evidential weight than any single
        // signal at full magnitude. A single optical reading crossing a threshold should
        // not drive a Red verdict; convergence of three+ independent cluster flags should.
        // Applied to recoveryScore (not just total) so it also participates in the
        // pain-based forceRed condition below.
        let convergenceBonus = (clusterCount >= ReadinessTuning.convergenceMinClusters) ? ReadinessTuning.convergencePenalty : 0
        recoveryScore += convergenceBonus

        let forceYellow = clusterCount >= ReadinessTuning.forceYellowClusters
        let forceRed = clusterCount >= ReadinessTuning.forceRedClusters
            || (manual.isSick && (hrvDown10 || rhrUp3 || tempUp03 || sleepShort1 || rrUp10))
            || (pain >= ReadinessTuning.painForceRedMinLevel && recoveryScore <= ReadinessTuning.painForceRedRecoveryMax)

        // MARK: - Truth color (based on recovery + overrides)
        // F-54 (owner decision 2026-12-20): the load term is no longer in the verdict. loadMod is still computed
        // and logged; `oldRuleTotal` / `oldRuleTruth` keep what the old rule (recovery + load) would have given.
        let total = recoveryScore
        let oldRuleTotal = recoveryScore + loadMod

        // Keep your preference: do not Yellow from one moderate negative.
        let yellowTotalCutoff = ReadinessTuning.yellowTotalCutoff
        let redTotalCutoff = ReadinessTuning.redTotalCutoff

        // Shared verdict logic: thresholds, cluster count, and force rules are identical
        // whether load is included or excluded. Called twice — once with total (full verdict)
        // and once with recoveryScore alone (load-stripped verdict for gate-origin detection).
        // S3 D: `floorYellow` is the illness carryover floor: green becomes yellow, nothing else changes.
        func verdictFor(_ score: Int, clusters: Int, forceRed: Bool, forceYellow: Bool, floorYellow: Bool = false) -> ReadinessStatus {
            var v: ReadinessStatus
            if score <= redTotalCutoff {
                v = .red
            } else if clusters >= ReadinessTuning.forceYellowClusters || score <= yellowTotalCutoff {
                v = .yellow
            } else {
                v = .green
            }
            if forceRed { v = .red }
            else if forceYellow, v != .red { v = .yellow }
            if floorYellow, v == .green { v = .yellow }
            return v
        }

        // S3 D: illness carryover. Sick logged on any of the previous tempSickCorroborationDays days and not
        // sick today floors the raw verdict at yellow (never raises yellow to red). Applied to rawTruth and
        // rawRecoveryTruth through this one verdictFor, and to preR1RawTruth below (from 2026-12-23, marked by
        // preR1Floored), so preR1 stays "the live rules without the temp rule".
        let illnessCarryover = !manual.isSick && sickInLog(before: today?.dayISO)
        let truthWithoutFloor = verdictFor(total, clusters: clusterCount, forceRed: forceRed, forceYellow: forceYellow)
        var truth = verdictFor(total, clusters: clusterCount, forceRed: forceRed, forceYellow: forceYellow, floorYellow: illnessCarryover)
        let illnessFloor: Bool? = illnessCarryover ? (truthWithoutFloor == .green && truth == .yellow) : nil
        // F-54: the old rule's raw verdict, through the same verdictFor and the same illness floor.
        let oldRuleTruth = verdictFor(oldRuleTotal, clusters: clusterCount, forceRed: forceRed, forceYellow: forceYellow, floorYellow: illnessCarryover)
        // Load-stripped verdict: same rules, loadMod excluded. Stored in the log so the
        // hysteresis gate can distinguish a load-origin yellow from a recovery-driven one.
        let rawRecoveryTruth = verdictFor(recoveryScore, clusters: clusterCount, forceRed: forceRed, forceYellow: forceYellow, floorYellow: illnessCarryover)

        // R1 counterfactual: the raw verdict the pre-R1 rule would have given (raw temp score, raw tempUp03
        // counted everywhere), through the SAME verdictFor. Logged as preR1RawTruth so the live verdicts can
        // be compared with owner labels.
        let clusterCountPreR1 = clusterCount + ((tempUp03Raw && !tempUp03) ? 1 : 0)
        let convergenceBonusPreR1 = (clusterCountPreR1 >= ReadinessTuning.convergenceMinClusters) ? ReadinessTuning.convergencePenalty : 0
        let recoveryPreR1 = nonTempRecovery + rawTempScore + convergenceBonusPreR1
        let forceYellowPreR1 = clusterCountPreR1 >= ReadinessTuning.forceYellowClusters
        let forceRedPreR1 = clusterCountPreR1 >= ReadinessTuning.forceRedClusters
            || (manual.isSick && (hrvDown10 || rhrUp3 || tempUp03Raw || sleepShort1 || rrUp10))
            || (pain >= ReadinessTuning.painForceRedMinLevel && recoveryPreR1 <= ReadinessTuning.painForceRedRecoveryMax)
        // F-54: no loadMod here either, so preR1 stays "the live rules without the temp rule".
        let preR1RawTruth = verdictFor(recoveryPreR1, clusters: clusterCountPreR1,
                                       forceRed: forceRedPreR1, forceYellow: forceYellowPreR1, floorYellow: illnessCarryover)

        // MARK: - Hysteresis gate (Option A: consecutive-day confirmation for Yellow→Green)
        // Raw computed verdict is stored to the log unconditionally every run.
        // The displayed truth is held at Yellow for one extra day if today's raw
        // verdict is Green but yesterday's stored rawTruth was not Green.

        let rawTruth = truth   // snapshot before any gating

        let todayISO: String = {
            let c = Calendar.current
            let comps = c.dateComponents([.year, .month, .day], from: Date())
            return String(format: "%04d-%02d-%02d",
                          comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
        }()

        // Persist today's raw verdict (always, before the gate modifies truth).
        // Cluster flag values are captured as-is from the clustering block above —
        // this does not change how those flags are computed.
        SharedStore.appendVerdictLog(
            DailyVerdictRecord(
                dateISO: todayISO,
                rawTotal: total,
                rawRecovery: recoveryScore,   // load-stripped target for sleep-composite validation
                rawTruth: rawTruth,
                hrvDown10: hrvDown10,
                hrvDownTrend: hrvDownTrend,
                hrvConcern: hrvConcern,
                rhrUp4: rhrUp3,
                sleepShort1: sleepShort1,
                tempUp03: tempUp03Raw,   // RAW flag, unchanged in meaning; the counted flag is tempUp03Raw && tempCorroborated
                rrUp10: rrUp10,
                sleepEffLow: sleepEffLow,
                sick: sickFlag,
                rawRecoveryTruth: rawRecoveryTruth,
                signalScores: SignalScores(
                    hrv: hrvScore, rhr: rhrScore, sleep: sleepScore, sleepEff: sleepEffOldRule,
                    temp: tempScore, spo2: spo2Score, rr: rrScore, pain: painScore, sick: sickScore,
                    convergenceBonus: convergenceBonus, loadMod: loadMod, effScored: false, loadScored: false
                ),
                tempCorroborated: tempCorroborated,
                preR1RawTruth: preR1RawTruth,
                illnessFloor: illnessFloor,
                oldRuleTotal: oldRuleTotal,
                oldRuleTruth: oldRuleTruth,
                preR1Floored: true
            )
        )

        // F-18: true = the gate held a raw green day because the log has no record before today at all
        // (first run). Selects the "Confirming: first day of data" label; nil otherwise.
        var firstRunHold = false

        if rawTruth == .green {
            let log_ = SharedStore.loadVerdictLog()
            // Find yesterday's record.
            let cal = Calendar.current
            let yesterdayISO: String = {
                let yesterday = cal.date(byAdding: .day, value: -1, to: Date()) ?? Date()
                let comps = cal.dateComponents([.year, .month, .day], from: yesterday)
                return String(format: "%04d-%02d-%02d",
                              comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
            }()

            let yesterdayRecord = log_.first(where: { $0.dateISO == yesterdayISO })

            if let yesterday = yesterdayRecord {
                let yWasYellow = yesterday.rawTruth != .green
                let yWasLoadOrigin = yesterday.rawRecoveryTruth == .green
                // F-67: a floor-only yellow (the verdict before the illness floor was green) has nothing to confirm.
                let yWasFloorOnly = yesterday.illnessFloor == true

                if yWasYellow && yWasFloorOnly {
                    #if DEBUG
                    print("🔓 Hysteresis gate: raw=green, yesterday=yellow (floor-only) → displayed=green (no hold)")
                    #endif
                } else if yWasYellow && !yWasLoadOrigin {
                    // Recovery-driven yellow: keep 1-day confirmation hold.
                    truth = .yellow
                    #if DEBUG
                    print("🔒 Hysteresis gate: raw=green, yesterday=\(yesterday.rawTruth.rawValue) origin=recovery → displayed=yellow (unconfirmed)")
                    #endif
                } else if yWasYellow && yWasLoadOrigin {
                    // Load-origin yellow: recovery was already clean; nothing to confirm.
                    #if DEBUG
                    print("🔓 Hysteresis gate: raw=green, yesterday=yellow (load-origin) → displayed=green (no hold)")
                    #endif
                } else {
                    // Yesterday was green.
                    #if DEBUG
                    print("✅ Hysteresis gate: raw=green, yesterday=green → displayed=green (confirmed)")
                    #endif
                }
            } else if log_.contains(where: { $0.dateISO < yesterdayISO }) {
                // F-18: yesterday is missing but earlier history exists (a mid-history gap): nothing to
                // confirm against, and no recovery-driven yellow is known, so no hold.
                #if DEBUG
                print("🔓 Hysteresis gate: raw=green, yesterday=nil, earlier history → displayed=green (no hold)")
                #endif
            } else {
                // First run: no record before today. Keep the one-day confirmation hold.
                truth = .yellow
                firstRunHold = true
                #if DEBUG
                print("🔒 Hysteresis gate: raw=green, no earlier record (first run) → displayed=yellow (unconfirmed)")
                #endif
            }
        }

        // Action derives from the RAW verdict, not the hysteresis-gated display truth.
        // A pure display-hold (rawTruth green, truth held amber for one-day confirmation)
        // must not issue a behavioral "reduce effort" recommendation — only genuine caution
        // (load- or recovery-driven yellow/red, where rawTruth itself is not green) stays
        // authoritative. Sick/high-pain still hard-bias to reduce cost.
        var action = rawTruth
        if manual.isSick || pain >= ReadinessTuning.painActionRedMinLevel { action = .red }

        // “Push permission” (general)
        let canPushKeyLift: Bool =
            (truth == .green)
            && !hrvDown10
            && !rhrUp3
            && !(tempUp03 || (tempWatch && (tempDeltaNow ?? 0) >= ReadinessTuning.tempWatchMagnitudeC))
            && !rrUp10
            && pain <= ReadinessTuning.pushMaxPain
            && !manual.isSick

        // Output strings. Single source of truth: the card (ReadinessPresentation) and the
        // Watch (WatchRootView reads actionTitle/actionMessage directly off the result) both
        // inherit these — so the gate-hold narration is authored HERE, not in presentation().
        let actionTitle: String
        let actionMessageBase: String

        // Gate hold: raw verdict is green but the display is held amber for one-day
        // confirmation. action is green here (see above) while truth is amber — narrate the
        // split rather than emitting a bare-green "train normally" with no reason for the amber.
        let gateHoldGreen = (action == .green && truth == .yellow)

        if gateHoldGreen {
            actionTitle = ReadinessHoldCopy.title
            actionMessageBase = ReadinessHoldCopy.message
        } else {
            switch action {
            case .green:
                actionTitle = canPushKeyLift ? "Train normally (push allowed)" : "Train normally"
                actionMessageBase = canPushKeyLift
                    ? "Run plan as written. You may push one key lift if form stays clean and effort is honest."
                    : "Run plan as written. Keep it clean—no extra cost or hero sets today."
            case .yellow:
                actionTitle = "Train with guardrails"
                actionMessageBase = """
                Run the plan, but avoid top-end effort. Stay honest with RIR and skip any push or intensifier work. If something feels off early, adjust instead of forcing it.
                """
            case .red:
                actionTitle = "Reduce cost today"
                actionMessageBase = "Reduce: choose the lowest-cost version of training (lighter loads and/or fewer sets). No intensifiers, no grinders."
            }
        }

        // R1: an uncorroborated rise at or above the watch magnitude (the same condition that blocks push)
        // gets one extra sentence, authored here so the card and the Watch inherit it.
        let tempWatchVisible = tempWatch && (tempDeltaNow ?? 0) >= ReadinessTuning.tempWatchMagnitudeC
        var actionMessage = tempWatchVisible ? actionMessageBase + " " + TempWatchCopy.sentence : actionMessageBase
        // S3 D: the floor needs a reason on the card and the Watch.
        if illnessFloor == true { actionMessage += " " + IllnessFloorCopy.sentence }

        // Keep flags short and useful
        let uniqueFlags = Array(Dictionary(grouping: flags, by: { $0 }).keys).prefix(ReadinessTuning.maxFlags)

        // Signal deltas returned in ReadinessResult (and read by hrvDeltaMS below). Declared
        // outside #if DEBUG so Release compiles; same arithmetic as the DEBUG-only versions
        // they replace.
        let hrvDeltaPct: Double? = {
            guard let cur = today?.hrvMS, let base = hrvBase, base > 0 else { return nil }
            return (cur - base) / base
        }()
        let rhrDeltaAbs: Double? = {
            guard let cur = today?.restingHR, let base = rhrBase else { return nil }
            return cur - base
        }()
        let sleepDeltaAbs: Double? = today?.sleepHours.map { $0 - sleepTarget }
        let tempDeltaAbs: Double? = {
            guard let cur = today?.wristTempDeltaC, let base = tempBase else { return nil }
            return cur - base
        }()
        let rrDeltaAbs: Double? = {
            guard let cur = today?.respiratoryRate, let base = rrBase else { return nil }
            return cur - base
        }()

        // DEBUG: explain readiness inputs + scoring
        #if DEBUG
        func fmt(_ x: Double?) -> String { x == nil ? "nil" : String(format: "%.2f", x!) }
        func fmtPct(_ x: Double?) -> String { x == nil ? "nil" : String(format: "%.1f%%", x! * 100) }

        let hrvCur = today?.hrvMS
        let rhrCur = today?.restingHR
        let sleepCur = today?.sleepHours
        let inBedCur = today?.sleepInBedHours
        let effCur = ReadinessEngine.efficiency(asleep: sleepCur, inBed: inBedCur, awakeMinutes: today?.sleepAwakeMinutes)
        let tempCur = today?.wristTempDeltaC
        let spo2Cur = today?.spo2Pct
        let rrCur = today?.respiratoryRate

        let spo2DeltaAbs: Double? = (spo2Cur != nil && spo2Base != nil) ? (spo2Cur! - spo2Base!) : nil
        let effDeltaAbs: Double? = (effCur != nil && effBase != nil) ? (effCur! - effBase!) : nil

        #if DEBUG
        if let r = today?.restingHR, !(r >= ReadinessTuning.rhrPlausibleMin && r <= ReadinessTuning.rhrPlausibleMax) {
            print("🧾 RHR ignored as implausible: \(r)")
        }
        if let h = today?.hrvMS, !(h >= ReadinessTuning.hrvPlausibleMin && h <= ReadinessTuning.hrvPlausibleMax) {
            print("🧾 HRV ignored as implausible: \(h)")
        }
        #endif
        
        print("🧠 Readiness Debug")
        print("  Today:   HRV=\(fmt(hrvCur)) RHR=\(fmt(rhrCur)) Sleep=\(fmt(sleepCur)) InBed=\(fmt(inBedCur)) Eff=\(fmt(effCur)) RR=\(fmt(rrCur)) Temp=\(fmt(tempCur)) SpO2=\(fmt(spo2Cur))")
        print("  Base:    HRV=\(fmt(hrvBase)) RHR=\(fmt(rhrBase)) SleepBase=\(fmt(sleepBase)) SleepTarget=\(String(format: "%.2f", sleepTarget)) EffBase=\(fmt(effBase)) RRBase=\(fmt(rrBase)) TempBase=\(fmt(tempBase)) SpO2=\(fmt(spo2Base))")
        print("  Δ:       HRV=\(fmtPct(hrvDeltaPct)) RHR=\(fmt(rhrDeltaAbs)) Sleep=\(fmt(sleepDeltaAbs)) Eff=\(fmt(effDeltaAbs)) RR=\(fmt(rrDeltaAbs)) Temp=\(fmt(tempDeltaAbs)) SpO2=\(fmt(spo2DeltaAbs))")
        print("  Scores:  HRV=\(hrvScore) RHR=\(rhrScore) Sleep=\(sleepScore) EffOldRule=\(sleepEffOldRule) RR=\(rrScore) Temp=\(tempScore) SpO2=\(spo2Score) pain=\(painScore) sick=\(sickScore) recovery=\(recoveryScore) load=\(loadMod) total=\(total)")
        print("  Cluster: hrvDown10=\(hrvDown10) hrvTrend=\(hrvDownTrend) hrvConcern=\(hrvConcern) rhrUp3=\(rhrUp3) sleepShort1=\(sleepShort1) sleepEffLow=\(sleepEffLow) rrUp10=\(rrUp10) tempUp03=\(tempUp03) sick=\(sickFlag) count=\(clusterCount) forceY=\(forceYellow) forceR=\(forceRed)")
        print("  Convergence: bonus=\(convergenceBonus) clusterCount=\(clusterCount)")
        print("  Output:  truth=\(truth.title) rawRecoveryTruth=\(rawRecoveryTruth.title) action=\(action.title) canPush=\(canPushKeyLift)")
        #endif

        
        
        let hrvDeltaMS: Double? = {
                    guard let pct = hrvDeltaPct, let base = hrvBase else { return nil }
                    return pct * base
                }()

        let effCurForResult = ReadinessEngine.efficiency(asleep: today?.sleepHours, inBed: today?.sleepInBedHours, awakeMinutes: today?.sleepAwakeMinutes)

        let effDeltaForResult: Double? = {
                            guard let cur = effCurForResult,
                                  let base = effBase else { return nil }
                            return cur - base
                        }()

        let availableCoreSignals = [
            today?.restingHR != nil,
            today?.hrvMS != nil,
            today?.sleepHours != nil,
            today?.respiratoryRate != nil,
            today?.wristTempDeltaC != nil,
            today?.spo2Pct != nil
        ].filter { $0 }.count

        let availableHighTrustSignals = [
            today?.restingHR != nil,
            today?.sleepHours != nil,
            today?.respiratoryRate != nil
        ].filter { $0 }.count

        let conflictingSignals = (
            hrvScore < 0 &&
            rhrScore >= 0 &&
            sleepScore >= 0 &&
            rrScore >= 0 &&
            tempScore >= 0
        )

        let signalAgreementCount = [
            hrvScore < 0,
            rhrScore < 0,
            sleepScore < 0,
            rrScore < 0,
            tempScore < 0,
            spo2Score < 0,
            painScore < 0,
            sickScore < 0
        ].filter { $0 }.count

        let confidence: ReadinessConfidence = {
            if availableHighTrustSignals < ReadinessTuning.confMinHighTrust || availableCoreSignals < ReadinessTuning.confMinCore {
                return .low
            }

            if conflictingSignals {
                return .medium
            }

            if availableHighTrustSignals >= ReadinessTuning.confHighHighTrust && availableCoreSignals >= ReadinessTuning.confHighCore && signalAgreementCount >= ReadinessTuning.confHighAgreement {
                return .high
            }

            if availableHighTrustSignals >= ReadinessTuning.confHighHighTrust && availableCoreSignals >= ReadinessTuning.confHighCore && signalAgreementCount == 0 {
                return .high
            }

            return .medium
        }()
        
        var drivers: [ReadinessDriver] = []

        // Short, signal-naming reason text — distinct from MetricDetailView's
        // longer "X% above/below baseline" interpretation text.
        func driverReason(_ label: String, isNegative: Bool) -> String {
            switch (label, isNegative) {
            case ("HRV", true):              return "Below baseline — often an early stress or recovery signal."
            case ("HRV", false):              return "Above baseline — a positive recovery signal."
            case ("RHR", true):               return "Elevated vs baseline — may reflect fatigue, illness, or strain."
            case ("RHR", false):              return "Below baseline — a positive recovery signal."
            case ("Sleep", true):             return "Short vs target — recovery and performance both take a hit."
            case ("Respiratory Rate", true):  return "Elevated overnight — frequently precedes other symptoms."
            case ("Wrist Temp", true):        return "Above baseline — worth watching for illness or inflammation."
            case ("SpO2", true):              return "Lower than usual overnight — can be noisy, watch for repeat patterns."
            case ("Pain", true):              return "Reported pain is elevated — train around it."
            case ("Sick", true):              return "Marked sick — recovery takes priority over training."
            default:                          return "Off from baseline."
            }
        }

        func addDriver(_ label: String, _ score: Int, consecutiveFlag: KeyPath<DailyVerdictRecord, Bool>? = nil) {
            guard score != 0 else { return }

            let isNegative = score < 0

            // Cluster flags only describe negative/concerning states, so only
            // look up a streak when this driver is actually a negative one.
            let consecutiveDays: Int = {
                guard isNegative, let kp = consecutiveFlag else { return 0 }
                return SharedStore.consecutiveDaysActive(flag: kp, asOf: todayISO)
            }()

            drivers.append(
                ReadinessDriver(
                    label: label,
                    impact: abs(score),
                    isNegative: isNegative,
                    reason: driverReason(label, isNegative: isNegative),
                    consecutiveDays: consecutiveDays
                )
            )
        }

        addDriver("HRV", hrvScore, consecutiveFlag: \.hrvDown10)
        addDriver("RHR", rhrScore, consecutiveFlag: \.rhrUp4)
        addDriver("Sleep", sleepScore, consecutiveFlag: \.sleepShort1)
        // S3: no "Sleep Efficiency" driver row; the score is retired (see sleepEffOldRule).
        addDriver("Respiratory Rate", rrScore, consecutiveFlag: \.rrUp10)
        addDriver("Wrist Temp", tempScore, consecutiveFlag: \.tempUp03)
        addDriver("SpO2", spo2Score)
        addDriver("Pain", painScore)
        addDriver("Sick", sickScore, consecutiveFlag: \.sick)

        let topDrivers = drivers
            .sorted { $0.impact > $1.impact }
            .prefix(ReadinessTuning.maxDrivers)
        
        let cardioLoad = today?.dailyTrimp ?? 0
        let mechanicalLoad = MechanicalLoadReader.read(for: Date())

        return ReadinessResult(
            truth: truth,
            rawTruth: rawTruth,
            action: action,
            confidence: confidence,
            flags: Array(uniqueFlags),
            drivers: Array(topDrivers),
            actionTitle: actionTitle,
            actionMessage: actionMessage,
            canPushKeyLift: canPushKeyLift,
            rhrDelta: rhrDeltaAbs,
            hrvDelta: hrvDeltaMS,
            sleepDelta: sleepDeltaAbs,
            tempDelta: tempDeltaAbs,
            rrDelta: rrDeltaAbs,
            effDelta: effDeltaForResult,
            effCur: effCurForResult,
            effBase: effBase,
            cardioLoad: cardioLoad,
            mechanicalLoad: mechanicalLoad,
            totalScore: total,
            rawRecoveryTruth: rawRecoveryTruth,
            rhrBase: rhrBase,
            hrvBase: hrvBase,
            sleepTarget: sleepTarget,
            tempBase: tempBase,
            rrBase: rrBase,
            spo2Base: spo2Base,
            trimpBase: trimpBase,
            tempCorroborated: tempCorroborated,
            loadMod: loadMod,
            illnessFloor: illnessFloor,
            firstRunHold: firstRunHold ? true : nil
        )
    }
}
