import Foundation
import os

// MARK: - Current Snapshot (what widget shows prominently)

struct SharedHealthSnapshot: Codable, Equatable {
    var restingHR: Int
    var hrv: Int
    var sleepHours: Double              // asleep hours (recovery signal)
    var sleepInBedHours: Double         // in-bed / sleep window estimate (sanity check)
    var updatedAt: Date

    // Today so far (load)
    var stepsToday: Int
    var activeEnergyTodayKcal: Int
    var exerciseMinutesToday: Int
    var standHoursToday: Double
    var workoutCountToday: Int
}

// MARK: - Sleep stage segments (relocated from HealthKitManager in Phase 2)
//
// Threaded through the TRANSIENT scoring path only — computed for the night(s)
// SleepQualityEngine scores in a given run, passed in, then discarded. They are
// deliberately NOT stored on DailyHealthPoint: every baseline-relative axis needs
// only the persisted per-stage scalars over the window, and putting segments on the
// 28-day history would bloat every WatchPayload.applicationContext push (size-capped
// tunnel). RAW as delivered by the extractor — SleepQualityEngine owns smoothing.

enum SleepStage: String, Codable, Equatable {
    case deep
    case rem
    case core
    case unspecified   // asleepUnspecified (iOS 16+) or legacy .asleep
    case awake
}

struct SleepSegment: Codable, Equatable {
    let stage: SleepStage
    let start: Date
    let end: Date
}

// MARK: - History (for trends + readiness)
// NOTE: UI can display last 7; storage/engine can use 28+.

struct DailyHealthPoint: Codable, Equatable, Identifiable {
    var id: String { dayISO }           // e.g. "2026-01-21"
    let dayISO: String

    // Physiology
    var restingHR: Double?              // bpm — PRIMARY signal (sleep-window RHR, falls back to Apple's restingHeartRate)
    var sleepWindowRHR: Double?          // computed from raw HR samples during verified sleepAnalysis "asleep" windows — same value feeding restingHR, kept for reference
    var appleRestingHR: Double?           // Apple's raw restingHeartRate — comparison field only, no longer the primary signal
    var hrvMS: Double?                  // milliseconds — PRIMARY signal (sleep-window HRV, falls back to Apple's heartRateVariabilitySDNN)
    var sleepWindowHRV: Double?          // computed from raw SDNN samples during verified sleepAnalysis "asleep" windows — comparison field vs. Apple's heartRateVariabilitySDNN
    var sleepHours: Double?             // hours asleep
    var sleepInBedHours: Double?        // in-bed / sleep window estimate
    var respiratoryRate: Double?        // breaths/min (sleep)
    var spo2Pct: Double?                // 0–100

    // Sleep architecture scalars (Phase 2 — derived from SleepDayBreakdown, persisted
    // across all 28 days for baseline-relative sub-scoring). Additive optionals: the
    // synthesized decoder fills them nil for history written before this schema, so no
    // migration is needed. Raw segments are intentionally NOT persisted here (see
    // SleepSegment note) — a non-staged night reads all-nil / zero stage minutes, and
    // "was this night staged?" is inferred as (deep+rem+core) > 0, not a stored flag.
    var sleepDeepMinutes: Double?       // merged minutes in asleepDeep
    var sleepREMMinutes: Double?        // merged minutes in asleepREM
    var sleepCoreMinutes: Double?       // merged minutes in asleepCore
    var sleepUnspecifiedMinutes: Double? // merged minutes in asleepUnspecified / legacy asleep
    var sleepAwakeMinutes: Double?      // merged minutes flagged awake within the window
    var sleepWindowStart: Date?         // earliest sleep-window start (bedtime) — latency + consistency
    var sleepWindowEnd: Date?           // latest sleep-window end (wake) — consistency
    var sleepPeriodMinutes: Double?     // first asleep → last asleep — the efficiency denominator (SPT)

    // Sleep Quality composite (0–100) for this night, backfilled across the window each
    // fetch (SleepQualityEngine scored with an expanding prior-only baseline). Additive
    // optional — nil for pre-backfill history or nights the engine returns .unavailable.
    // Rides the Watch payload (one Double, negligible) and restores the sparkline. Per-axis
    // sub-scores are NOT here — they live in SharedStore's sleep-axis side log to keep the
    // Watch-bound blob lean (same split rationale as raw segments).
    var sleepCompositeScore: Double?

    // Wrist Temperature (sleeping; Apple Watch)
    // Apple's appleSleepingWristTemperature delivers a value already expressed as a
    // deviation from the user's personal baseline (typically ±1–2 °C), not absolute
    // skin temperature. The field name is correct; tempBase in ReadinessEngine is the
    // median of these stored deltas (≈ 0 for a well-calibrated baseline), and the
    // engine computes d = cur − tempBase to capture drift from that personal center.
    var wristTempDeltaC: Double?        // °C deviation from Apple's personal baseline

    // Load / activity
    var steps: Double?                  // count
    var activeEnergyKcal: Double?       // kcal
    var exerciseMinutes: Double?        // minutes
    var standHours: Double?             // hours

    // Workouts
    var workoutCount: Double?           // count
        var workoutMinutes: Double?         // minutes
        var workoutEnergyKcal: Double?      // kcal
        var workoutAvgHR: Double?           // average HR across workouts (bpm)
    var dailyTrimp: Double?             // Bannister TRIMP training stress score
        var mechanicalLoad: Double?         // ElitePerformance intensity-weighted volume score

    // Body composition (smart scale via Apple Health)
    var bodyWeightLb: Double?           // pounds
    var bodyFatPct: Double?             // 0–100
    var leanMassLb: Double?             // pounds (proxy for “muscle mass”)
}

// MARK: - Night context tags (capture/log only; no scoring effect)

/// Per-night context that may explain a signal (e.g. a heated room inflating wrist temp).
/// Stored by SharedStore.setNightContextTag; nothing in the engine reads it.
enum NightContextTag: String, Codable, CaseIterable {
    case warmRoom
}

// MARK: - Manual readiness inputs (minimal)

struct ManualReadinessInputs: Codable, Equatable {
    /// 0–10. The only “body reality” input we keep.
    var painLevel: Int

    /// True only when clearly sick/systemic (feverish, aches, chest crud, heavy fatigue).
    var isSick: Bool

    /// yyyy-MM-dd the values were entered; they expire at the next calendar day (enforced in
    /// SharedStore.loadManual). nil = written before this field existed, which counts as expired.
    var enteredDateISO: String? = nil

    static let `default` = ManualReadinessInputs(
        painLevel: 0,
        isSick: false
    )
}

// MARK: - DXA (manual body comp snapshots)

struct DXAScan: Codable, Equatable, Identifiable {
    /// Stable id for edits/updates. Use scan date (ISO) as identity.
    var id: String { dateISO }
    let dateISO: String   // "yyyy-MM-dd"

    // Scan metadata
    var device: String?
    var heightIn: Double?
    var weightLb: Double?

    // Core totals
    var totalMassLb: Double?
    var leanMassLb: Double?
    var fatMassLb: Double?
    var bodyFatPct: Double?

    // Distribution
    var androidFatPct: Double?
    var gynoidFatPct: Double?
    var androidGynoidRatio: Double?

    // Visceral (VAT)
    var vatVolumeCm3: Double?
    var vatMassLb: Double?
    var vatAreaCm2: Double?

    // Optional
    var rmrKcalPerDay: Int?
    var totalBmd: Double?
    var totalTScore: Double?
}

// MARK: - Manual body measurements (tape)

struct BodyMeasurementEntry: Codable, Equatable, Identifiable {
    /// Stable id for edits/updates. Use date (ISO) as identity.
    var id: String { dateISO }
    let dateISO: String   // "yyyy-MM-dd"

    // Core (highest signal)
    var waistNavelIn: Double?
    var waistNarrowIn: Double?
    var hipIn: Double?

    // Optional limb measurements (lean-retention proxies)
    var upperArmFlexedIn: Double?
    var thighMidIn: Double?

    // Optional notes
    var note: String?
}

// MARK: - Sleep Quality Result (Phase 2 — Option B: intrinsic composite, no autonomic axis)
//
// The composite is a weighted blend of up to five INTRINSIC axes. Autonomic recovery
// is deliberately absent (ReadinessEngine owns HRV/RHR/RR/temp), so this score can feed
// readiness later without double-counting.
//
// Everything the UI and the human message need is stored here as a COMPUTED value —
// nothing downstream re-derives a score or an input. Scalars only (segments never land
// here), so the whole struct rides ReadinessResult → WatchPayload safely.

enum SleepAxis: String, Codable, Equatable {
    case architecture       // per-stage minutes + proportions vs baseline
    case duration           // asleep vs dynamic need
    case efficiency         // efficiency / onset latency / WASO
    case fragmentation      // discrete wake bouts + interspersed awake time
    case consistency        // SD of midpoint / bed / wake over rolling window

    var title: String {
        switch self {
        case .architecture:  return "Architecture"
        case .duration:      return "Duration"
        case .efficiency:    return "Efficiency"
        case .fragmentation: return "Fragmentation"
        case .consistency:   return "Consistency"
        }
    }
}

enum SleepQualityVerdict: String, Codable, Equatable {
    case excellent
    case good
    case fair
    case poor

    var title: String {
        switch self {
        case .excellent: return "Excellent"
        case .good:      return "Good"
        case .fair:      return "Fair"
        case .poor:      return "Poor"
        }
    }
}

/// One axis of the composite. `available == false` means the axis was dropped this
/// night (e.g. architecture/fragmentation on an unstaged night); its `effectiveWeight`
/// is then 0 and it contributes nothing. `effectiveWeight` is the POST-renormalization
/// weight (available weights always sum to ~100), so `score * effectiveWeight` can be
/// summed directly to reproduce the composite with no re-derivation.
struct SleepSubScore: Codable, Equatable {
    let axis: SleepAxis
    let score: Double            // 0–100 for this axis
    let effectiveWeight: Double  // 0–100, renormalized across available axes; 0 when dropped
    let available: Bool
}

/// Raw computed inputs behind each axis. Stored so the UI/message read the same numbers
/// the score was built from, and so baseline-relative axes can later be recomputed from
/// persisted scalars without touching raw segments again.
struct SleepQualityInputs: Codable, Equatable {
    // Architecture (minutes; proportions are score-time derived from these)
    var deepMinutes: Double
    var remMinutes: Double
    var coreMinutes: Double
    var unspecifiedMinutes: Double
    var awakeMinutes: Double
    var totalAsleepMinutes: Double

    // Duration vs dynamic need (hours)
    var sleepHours: Double          // asleep hours scored
    var sleepNeedHours: Double      // dynamic target = baseline + strain + debt − nap
    var baselineNeedHours: Double   // personal baseline component
    var strainAdjustHours: Double   // prior-day TRIMP + mechanical-load add-on
    var sleepDebtHours: Double      // trailing 3–4 night accumulated shortfall
    var napCreditHours: Double      // daytime nap offset

    // Efficiency / latency / WASO
    var efficiency: Double          // 0–1, asleep/inBed
    var onsetLatencyMinutes: Double // window start → first asleep segment
    var wasoMinutes: Double         // wake after sleep onset (total)
    var awakeningCount: Int         // all awakenings (pre min-bout filter)

    // Fragmentation (POST 5-min min-bout smoothing)
    var wakeBoutCount: Int              // discrete awakenings ≥ min-bout
    var interspersedAwakeMinutes: Double // awake time inside counted bouts

    // Consistency (rolling-window SDs; nil when window too short)
    var midpointSDMinutes: Double?
    var bedtimeSDMinutes: Double?
    var wakeSDMinutes: Double?
}

struct SleepQualityResult: Codable, Equatable {
    var composite: Double            // 0–100, weighted over AVAILABLE axes (renormalized)
    var verdict: SleepQualityVerdict // banded from composite (thresholds are engine constants)
    var subScores: [SleepSubScore]   // one per axis; dropped axes carry available=false, weight=0
    var inputs: SleepQualityInputs   // raw computed inputs (no downstream re-derivation)
    var flags: [String]              // short human tags, derived from subScores/inputs

    // False ⇒ no trustworthy staged data this night ⇒ architecture + fragmentation are
    // dropped and the remaining weights renormalized. `availableAxes` records exactly
    // which axes ran so the message never asserts a verdict on an axis that didn't.
    var hasStagedData: Bool
    var availableAxes: [SleepAxis]

    // Warm-up marker for validation. True ONLY when every axis ran AND architecture was
    // scored against the PERSONAL staged baseline (not reference proportions, not the
    // core-only neutral). Early backfilled days fail this — they're scored by a different
    // estimator than production, so the correlation must exclude non-matured days. Emitted
    // by the engine; never reconstructed downstream.
    var matured: Bool

    var message: String              // human verdict; MUST derive only from subScores/inputs
}

extension SleepQualityResult {
    /// Explicit "no scoreable sleep this run" placeholder (no sleep samples, or duration
    /// below the engine's floor). Distinct from `nil` on ReadinessResult, which means the
    /// sleep engine hasn't run yet. All axes unavailable; composite 0.
    static let unavailable = SleepQualityResult(
        composite: 0,
        verdict: .poor,
        subScores: [],
        inputs: SleepQualityInputs(
            deepMinutes: 0, remMinutes: 0, coreMinutes: 0, unspecifiedMinutes: 0,
            awakeMinutes: 0, totalAsleepMinutes: 0,
            sleepHours: 0, sleepNeedHours: 0, baselineNeedHours: 0,
            strainAdjustHours: 0, sleepDebtHours: 0, napCreditHours: 0,
            efficiency: 0, onsetLatencyMinutes: 0, wasoMinutes: 0, awakeningCount: 0,
            wakeBoutCount: 0, interspersedAwakeMinutes: 0,
            midpointSDMinutes: nil, bedtimeSDMinutes: nil, wakeSDMinutes: nil
        ),
        flags: [],
        hasStagedData: false,
        availableAxes: [],
        matured: false,
        message: "No sleep data to score."
    )
}

// MARK: - Sleep-axis diagnostic log (side store, NOT Watch-bound)
//
// Per-day per-axis breakdown persisted to SharedStore only — kept OFF DailyHealthPoint so
// the Watch payload stays lean. Its job: when the composite↔readiness correlation is weak,
// show WHICH axis is responsible. Written in the same backfill pass as sleepCompositeScore.

struct SleepAxisLogRecord: Codable, Equatable {
    let dateISO: String
    let composite: Double
    let matured: Bool
    let availableAxes: [SleepAxis]
    let subScores: [SleepSubScore]
}

// MARK: - Readiness Result

enum ReadinessStatus: String, Codable {
    case green
    case yellow
    case red

    var title: String {
        switch self {
        case .green: return "Green"
        case .yellow: return "Yellow"
        case .red: return "Red"
        }
    }

    var guidance: String {
        switch self {
        case .green: return "Green: train normally"
        case .yellow: return "Yellow: train with guardrails"
        case .red: return "Red: reduce cost today"
        }
    }
}

enum ReadinessConfidence: String, Codable, Equatable {
    case low
    case medium
    case high

    var title: String {
        switch self {
        case .low: return "Low confidence"
        case .medium: return "Medium confidence"
        case .high: return "High confidence"
        }
    }
}

struct ReadinessDriver: Codable, Equatable {
    let label: String
    let impact: Int
    let isNegative: Bool
    let reason: String           // short, signal-naming text (distinct from MetricDetailView's interpretation text)
    let consecutiveDays: Int     // 0 = not an active cluster flag; 1 = first day; 2+ = sustained
}

// MARK: - Verdict History (hysteresis log)

/// One entry per day in the rolling 30-day verdict log.
/// Stores the *raw* computed values before any gating so the gate always
/// looks at underlying scores, not already-filtered output.
///
/// Cluster flags are additive on top of the original (dateISO, rawTotal, rawTruth)
/// schema. Older stored records won't have them — decodeIfPresent defaults to
/// false so existing log entries decode cleanly without migration.
/// Per-signal integer scores behind a day's verdict, as the engine computed them.
/// Identity: hrv + rhr + sleep + (sleepEff only when effScored != false) + temp + spo2 + rr + pain + sick + convergenceBonus == rawRecovery,
/// and rawRecovery + loadMod == rawTotal.
struct SignalScores: Codable, Equatable {
    var hrv: Int
    var rhr: Int
    var sleep: Int
    var sleepEff: Int
    var temp: Int
    var spo2: Int
    var rr: Int
    var pain: Int
    var sick: Int
    var convergenceBonus: Int
    var loadMod: Int
    /// S3: false once sleepEff stopped entering rawRecovery (sleepEff then holds the score the OLD rule would
    /// have given, logged for review). nil = a record written before S3, where sleepEff was scored.
    var effScored: Bool? = nil
    /// F-54: false once loadMod stopped entering the verdict (loadMod is still computed and logged; the record's
    /// oldRuleTotal / oldRuleTruth hold what the old rule would have given). nil = written before F-54, load scored.
    var loadScored: Bool? = nil
}

struct DailyVerdictRecord: Codable, Equatable {
    let dateISO: String          // "yyyy-MM-dd"
    let rawTotal: Int            // recoveryScore + loadMod before gating

    // Load-STRIPPED recovery component (recoveryScore, before + loadMod). Logged so the
    // sleep composite can be validated against a target that does NOT already contain the
    // day's load — rawTotal does (via loadMod), which confounds composite↔readiness. Optional
    // + forward-only: nil for records written before this field existed; the validator
    // simply skips those days until enough load-stripped pairs accrue.
    let rawRecovery: Int?

    let rawTruth: ReadinessStatus

    let hrvDown10: Bool
    let hrvDownTrend: Bool
    let hrvConcern: Bool
    let rhrUp4: Bool
    let sleepShort1: Bool
    let tempUp03: Bool
    let rrUp10: Bool
    let sleepEffLow: Bool
    let sick: Bool

    // Load-stripped verdict: the ReadinessStatus that would result from recovery signals
    // alone (loadMod = 0), using identical thresholds, cluster count, and force rules.
    // Forward-only: old records decode absent key → rawTruth (conservative: disables the
    // load-origin gate-skip for those days, matching the old no-skip behavior).
    let rawRecoveryTruth: ReadinessStatus

    // Per-signal scores (see SignalScores). Optional + forward-only: nil for records written before
    // this field existed (decodeIfPresent), same pattern as rawRecovery.
    let signalScores: SignalScores?

    // R1 (additive, optional, forward-only). `tempUp03` above stays the RAW flag.
    //   tempCorroborated: nil = no raw temp signal that day; false = raw signal not corroborated
    //                     (temp scored 0, tempUp03 not counted); true = corroborated (scored as before).
    //   preR1RawTruth:    the raw verdict the pre-R1 rule would have given, from the same verdictFor.
    let tempCorroborated: Bool?
    let preR1RawTruth: ReadinessStatus?

    // S3 D (additive, optional, forward-only): the illness carryover floor. nil = no sick record in the
    // previous `tempSickCorroborationDays` days (or sick today); false = one existed but the day was already
    // yellow or red; true = the floor changed the raw verdict from green to yellow. preR1RawTruth is never floored.
    let illnessFloor: Bool?

    // F-54 (additive, optional, forward-only): the total and raw verdict the OLD rule would have given, with
    // loadMod in the score (recovery + loadMod, through the same verdictFor and the same illness floor).
    // nil = written before F-54, when rawTotal and rawTruth were themselves the old rule.
    let oldRuleTotal: Int?
    let oldRuleTruth: ReadinessStatus?
    // preR1 floor, 2026-12-23 (additive, optional, forward-only): true = preR1RawTruth on this record applies the illness floor.
    // nil = written before, when preR1RawTruth was not floored. Marks the day preR1 changed meaning.
    let preR1Floored: Bool?

    init(
        dateISO: String,
        rawTotal: Int,
        rawRecovery: Int? = nil,
        rawTruth: ReadinessStatus,
        hrvDown10: Bool = false,
        hrvDownTrend: Bool = false,
        hrvConcern: Bool = false,
        rhrUp4: Bool = false,
        sleepShort1: Bool = false,
        tempUp03: Bool = false,
        rrUp10: Bool = false,
        sleepEffLow: Bool = false,
        sick: Bool = false,
        rawRecoveryTruth: ReadinessStatus,
        signalScores: SignalScores? = nil,
        tempCorroborated: Bool? = nil,
        preR1RawTruth: ReadinessStatus? = nil,
        illnessFloor: Bool? = nil,
        oldRuleTotal: Int? = nil,
        oldRuleTruth: ReadinessStatus? = nil,
        preR1Floored: Bool? = nil
    ) {
        self.dateISO = dateISO
        self.rawTotal = rawTotal
        self.rawRecovery = rawRecovery
        self.rawTruth = rawTruth
        self.hrvDown10 = hrvDown10
        self.hrvDownTrend = hrvDownTrend
        self.hrvConcern = hrvConcern
        self.rhrUp4 = rhrUp4
        self.sleepShort1 = sleepShort1
        self.tempUp03 = tempUp03
        self.rrUp10 = rrUp10
        self.sleepEffLow = sleepEffLow
        self.sick = sick
        self.rawRecoveryTruth = rawRecoveryTruth
        self.signalScores = signalScores
        self.tempCorroborated = tempCorroborated
        self.preR1RawTruth = preR1RawTruth
        self.illnessFloor = illnessFloor
        self.oldRuleTotal = oldRuleTotal
        self.oldRuleTruth = oldRuleTruth
        self.preR1Floored = preR1Floored
    }

    private enum CodingKeys: String, CodingKey {
        case dateISO, rawTotal, rawRecovery, rawTruth
        case hrvDown10, hrvDownTrend, hrvConcern, rhrUp4, sleepShort1, tempUp03, rrUp10, sleepEffLow, sick
        case rawRecoveryTruth
        case signalScores
        case tempCorroborated, preR1RawTruth
        case illnessFloor
        case oldRuleTotal, oldRuleTruth
        case preR1Floored
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dateISO = try c.decode(String.self, forKey: .dateISO)
        rawTotal = try c.decode(Int.self, forKey: .rawTotal)
        rawRecovery = try c.decodeIfPresent(Int.self, forKey: .rawRecovery)   // nil for pre-schema records
        rawTruth = try c.decode(ReadinessStatus.self, forKey: .rawTruth)

        // Additive fields: default to false for log entries written before this schema change.
        hrvDown10 = try c.decodeIfPresent(Bool.self, forKey: .hrvDown10) ?? false
        hrvDownTrend = try c.decodeIfPresent(Bool.self, forKey: .hrvDownTrend) ?? false
        hrvConcern = try c.decodeIfPresent(Bool.self, forKey: .hrvConcern) ?? false
        rhrUp4 = try c.decodeIfPresent(Bool.self, forKey: .rhrUp4) ?? false
        sleepShort1 = try c.decodeIfPresent(Bool.self, forKey: .sleepShort1) ?? false
        tempUp03 = try c.decodeIfPresent(Bool.self, forKey: .tempUp03) ?? false
        rrUp10 = try c.decodeIfPresent(Bool.self, forKey: .rrUp10) ?? false
        sleepEffLow = try c.decodeIfPresent(Bool.self, forKey: .sleepEffLow) ?? false
        sick = try c.decodeIfPresent(Bool.self, forKey: .sick) ?? false
        // Old records default to rawTruth → gate-skip stays disabled for those days.
        rawRecoveryTruth = try c.decodeIfPresent(ReadinessStatus.self, forKey: .rawRecoveryTruth) ?? rawTruth
        signalScores = try c.decodeIfPresent(SignalScores.self, forKey: .signalScores)   // nil for older records
        tempCorroborated = try c.decodeIfPresent(Bool.self, forKey: .tempCorroborated)
        preR1RawTruth = try c.decodeIfPresent(ReadinessStatus.self, forKey: .preR1RawTruth)
        illnessFloor = try c.decodeIfPresent(Bool.self, forKey: .illnessFloor)
        oldRuleTotal = try c.decodeIfPresent(Int.self, forKey: .oldRuleTotal)
        oldRuleTruth = try c.decodeIfPresent(ReadinessStatus.self, forKey: .oldRuleTruth)
        preR1Floored = try c.decodeIfPresent(Bool.self, forKey: .preR1Floored)
    }
}

/// Called by SharedStore.appendVerdictLog on a stored write (main app, persistence not suppressed), with the
/// incoming record and the log as it stood BEFORE the upsert, and the write time. The app installs
/// SelfReportStore.captureSettle here at launch (not under XCTest); nil = no observer.
enum VerdictLogWriteHook {
    static var beforeUpsert: ((DailyVerdictRecord, [DailyVerdictRecord], Date) -> Void)? = nil
}

// MARK: - Displayed truth from the verdict log
//
// The verdict log stores each day's RAW truth (before the hysteresis gate) and its load-stripped
// rawRecoveryTruth, not the truth that was displayed. Nothing changes `truth` after the gate in
// ReadinessEngine.evaluate(), so the displayed truth is a pure function of the day's raw truth and the
// previous calendar day's record. This is a COPY of that gate rule (evaluate() is not touched); the
// parity test in DisplayedTruthTests runs evaluate() on fixtures and fails if the two ever disagree.
enum DisplayedTruth {
    static func resolve(raw: ReadinessStatus, previous: DailyVerdictRecord?) -> ReadinessStatus {
        // The gate acts only on a raw green day.
        guard raw == .green else { return raw }
        // No record for the previous day (first run, or a day the app never evaluated): held.
        guard let previous else { return .yellow }
        // Yesterday green: confirmed.
        guard previous.rawTruth != .green else { return .green }
        // Yesterday not green. If recovery alone was green, the cause was load: nothing to confirm.
        // Otherwise the cause was recovery signals: hold one more day.
        return previous.rawRecoveryTruth == .green ? .green : .yellow
    }
}

// MARK: - Gate-hold / load-caution copy (single source across surfaces)
//
// Hysteresis "Option A" holds a raw-green day at an amber DISPLAY for one-day confirmation.
// On such a day `action` reads green (recommendation) while `truth` reads amber (badge).
// These strings narrate that split and are authored ONCE here so both the engine-baked
// actionTitle/actionMessage (which WatchRootView reads directly) and the card presentation
// render identical copy. Worded to read gracefully on a cold start (absent yesterday) too:
// never implies recovery is provisional or suppressed when history is merely new.
enum ReadinessHoldCopy {
    static let title = "Recovery looks good — confirming"
    static let subline = "Confirming before clearing"
    static let message = "Recovery is green today. We’re confirming it with another day of data before clearing the badge to green — train normally and keep it clean, no extra cost or hero sets."
}

// R1: the one sentence appended to actionMessage when an uncorroborated temp rise is at or above
// `ReadinessTuning.tempWatchMagnitudeC` (the same condition that blocks push).
// S3 D: the one sentence appended to actionMessage on a day the illness carryover floor held the verdict at yellow.
enum IllnessFloorCopy {
    static let sentence = "Held at yellow: you logged sick in the last few days."
}

enum TempWatchCopy {
    static let sentence = "Wrist temp is up with nothing corroborating it. Watching, not scoring."
}

// Yellow driven purely by training/activity LOAD (no negative recovery drivers). Attributes
// the caution to load, not to recovery signals — the count==0 case the old
// `count==1 ? isolated : cluster` ternary used to misroute into the recovery-cluster copy.
enum ReadinessLoadCopy {
    static let subline = "Load is elevated"
    static let explanation = "Recovery signals look fine — today’s training and activity load is what’s pulling readiness down. Run a controlled session and avoid stacking more cost on top."
}

// Green day where a push is not allowed ONLY because of the load term: the same clauses with the load
// removed would allow it (canPushKeyLiftWithoutLoad == true). Attributes the "not a push day" to load,
// not to recovery, which is what the generic .greenNoPush copy ("not strong enough") implied.
enum ReadinessGreenNoPushLoadCopy {
    static let explanation = "Recovery signals are within range. Today’s training and activity load is already high, so there’s no case for pushing. Run the plan cleanly."
}

// Yellow driven by LOAD with a green recovery-only verdict (rawRecoveryTruth == .green) but one or
// more negative recovery drivers that were too small to move that verdict. Same load framing as
// ReadinessLoadCopy, plus a plain mention of the minor drivers (named as the driver rows name
// them), instead of the recovery-caution copy.
enum ReadinessLoadMinorDriversCopy {
    /// "Sleep" / "HRV and Sleep" / "HRV, Sleep and RHR" (no serial comma).
    static func joinedNames(_ labels: [String]) -> String {
        guard let last = labels.last else { return "" }
        if labels.count == 1 { return last }
        return labels.dropLast().joined(separator: ", ") + " and " + last
    }

    static func explanation(negativeLabels: [String]) -> String {
        let verb = negativeLabels.count == 1 ? "is" : "are"
        return "Today’s training and activity load is what’s pulling readiness down. Recovery is within range, though \(joinedNames(negativeLabels)) \(verb) a bit off. Run a controlled session and avoid stacking more cost on top."
    }
}

// Red driven purely by LOAD: action is red while the load-stripped recovery verdict
// (rawRecoveryTruth) is green. Attributes the red to load, not recovery — the case the
// generic .red copy ("Recovery is compromised") misdescribed.
enum ReadinessRedLoadCopy {
    static let headline = "Heavy load today"
    static let subline = "Recovery signals are within range"
    static let explanation = "Today’s training pushed load well above your usual. The red reflects load, not recovery. Keep the rest of today easy."
}

// Why the headline verdict colour differs from the recommended action. Derived from fields the engine already
// returns plus the stored manual inputs (the result does not carry sick/pain); ReadinessEngine is untouched.
// nil = they agree, so there is nothing to explain.
nonisolated enum DivergenceReason: Codable, Equatable {
    case sick
    case pain(Int)
    case held

    /// Full wording (Watch, detail surfaces).
    var text: String {
        switch self {
        case .sick:          return "Sick reported"
        case .pain(let n):   return "Pain reported (\(n)/10)"
        case .held:          return "Held from yesterday"
        }
    }

    /// Few characters, for a widget header next to the verdict pill.
    var shortText: String {
        switch self {
        case .sick: return "Sick"
        case .pain: return "Pain"
        case .held: return "Held"
        }
    }

    /// Mirrors how the engine builds `action` from `rawTruth` (a sick or pain >= 7 day is forced red) and how
    /// the hysteresis gate builds `truth` (a raw green held amber). Sick wins over pain; both win over a hold.
    static func make(truth: ReadinessStatus, rawTruth: ReadinessStatus, action: ReadinessStatus,
                     manual: ManualReadinessInputs) -> DivergenceReason? {
        guard truth != action else { return nil }
        let pain = min(max(manual.painLevel, 0), 10)
        if (manual.isSick || pain >= 7) && rawTruth != .red {
            return manual.isSick ? .sick : .pain(pain)
        }
        if truth != rawTruth { return .held }
        return nil
    }

    static func make(result: ReadinessResult, manual: ManualReadinessInputs) -> DivergenceReason? {
        make(truth: result.truth, rawTruth: result.rawTruth, action: result.action, manual: manual)
    }
}

struct ReadinessResult: Codable, Equatable {
    var truth: ReadinessStatus          // gated/displayed truth color
    var rawTruth: ReadinessStatus       // raw computed truth (before hysteresis gate)
    var action: ReadinessStatus         // what we recommend doing today (may be softened)
    var confidence: ReadinessConfidence
    var flags: [String]                 // top drivers
    var drivers: [ReadinessDriver]
    var actionTitle: String
    var actionMessage: String
    var canPushKeyLift: Bool            // general "push permission"
    var rhrDelta: Double?               // today - baseline bpm
    var hrvDelta: Double?               // today - baseline ms
    var sleepDelta: Double?             // today - sleepTarget hours
    var tempDelta: Double?              // today - baseline °C
    var rrDelta: Double?                // today - baseline br/min
    var effDelta: Double?               // today - baseline efficiency (0–1 scale)
    var effCur: Double?                 // today's engine efficiency (asleep/inBed, guarded, 0–1)
    var effBase: Double?                // engine's 28-day baseline efficiency (0–1)
    var cardioLoad: Double              // TRIMP (Bannister formula)
    var mechanicalLoad: Double          // EP intensity-weighted volume (UserDefaults shared store)
    // Additive, display-only: the engine already computes this internally (recoveryScore +
    // loadMod) but previously didn't return it. Exposes the existing value for the Watch
    // verdict ring / complication ("+1", "-3") — does not change how it's computed.
    var totalScore: Int = 0

    // Sleep composite (Phase 2). Computed by SleepQualityEngine, not ReadinessEngine, and
    // assigned into the result by the pipeline (Phase 5) — same reason totalScore carries a
    // default: ReadinessEngine.evaluate() and `.empty` construct ReadinessResult without it.
    //   nil          = sleep engine hasn't run yet this session
    //   .unavailable = it ran but had no scoreable sleep
    // Scalars only, so it rides WatchPayload with no size regression.
    var sleepQuality: SleepQualityResult? = nil

    // Load-stripped verdict (recoveryScore alone, same thresholds/cluster rules) — the value the
    // engine already computes and logs as DailyVerdictRecord.rawRecoveryTruth. Lets presentation
    // tell a load-caused red (rawRecoveryTruth == .green) from a recovery-caused one.
    //   nil = not populated (snapshots/payloads encoded before this field existed, `.empty`)
    var rawRecoveryTruth: ReadinessStatus? = nil

    // `canPushKeyLift` recomputed with the load term removed (see ReadinessEngine): the same clauses,
    // with the load-stripped recovery verdict (not gate-held) in place of `truth == .green`, and no
    // `loadMod` clause. Lets presentation say a no-push day is load-blocked.
    //   nil = not populated (snapshots/payloads encoded before this field existed, `.empty`)
    var canPushKeyLiftWithoutLoad: Bool? = nil

    // The baselines evaluate() already computes and scores against, exposed unchanged (additive, not read
    // by any consumer yet). `sleepTarget` is the engine's sleep reference (R3: the fixed ReadinessTuning.sleepNeedHours, 7.5 h).
    // `tempBase` is nil with fewer than 3 baseline samples. `trimpBase` is the median of positive baseline TRIMP.
    //   nil = not populated (snapshots/payloads encoded before these fields existed, `.empty`) or no data
    var rhrBase: Double? = nil
    var hrvBase: Double? = nil
    var sleepTarget: Double? = nil
    var tempBase: Double? = nil
    var rrBase: Double? = nil
    var spo2Base: Double? = nil
    var trimpBase: Double? = nil

    // R1: true = a raw temp signal was corroborated (scored as before); false = it fired but was not
    // (temp scored 0, not counted); nil = no raw temp signal, or encoded before this field existed.
    // Display-only: the temp tile uses it for tone.
    var tempCorroborated: Bool? = nil

    // F-54: the load term, still computed but no longer in the verdict. Display-only: drives the card's
    // activity line. nil = encoded before this field existed, or `.empty`.
    var loadMod: Int? = nil

    // F-60: true = the illness carryover floor held a green-scoring day at yellow (the record's illnessFloor).
    // Display-only: selects the floor card state. nil = no floor, or encoded before this field existed.
    var illnessFloor: Bool? = nil
}
extension ReadinessResult {
    /// Inert placeholder shown only for the instant between view creation and the
    /// first explicit ReadinessEngine.evaluate() call (onAppear with cached history).
    /// Deliberately does NOT call evaluate() — see ContentView's `readiness` @State var.
    static let empty = ReadinessResult(
        truth: .yellow,
        rawTruth: .yellow,
        action: .yellow,
        confidence: .low,
        flags: [],
        drivers: [],
        actionTitle: "",
        actionMessage: "",
        canPushKeyLift: false,
        rhrDelta: nil,
        hrvDelta: nil,
        sleepDelta: nil,
        tempDelta: nil,
        rrDelta: nil,
        effDelta: nil,
        effCur: nil,
        effBase: nil,
        cardioLoad: 0,
        mechanicalLoad: 0
    )

    var driverSummary: String {
        if drivers.isEmpty {
            return "No meaningful deviations"
        }

        let negatives = drivers.filter { $0.isNegative }

        if negatives.count >= 2 {
            return negatives
                .map { "\($0.label) ↓" }
                .joined(separator: ", ")
        }

        if negatives.count == 1, let d = negatives.first {
            return "\(d.label) ↓ (isolated)"
        }

        return drivers
            .map { "\($0.label) \($0.isNegative ? "↓" : "↑")" }
            .joined(separator: ", ")
    }
    var explanationSummary: String {
        if drivers.isEmpty {
            return "No major recovery concerns detected."
        }

        let negativeDrivers = drivers.filter { $0.isNegative }

        if negativeDrivers.count >= 2 {
            return "Multiple recovery signals are outside their normal range."
        }

        if negativeDrivers.contains(where: { $0.label == "HRV" }) {
            return "HRV is down, but the overall readiness decision accounts for the full recovery picture."
        }

        return "Readiness is being shaped by \(driverSummary)."
    }
}

// MARK: - Widget Projection (dumb-mirror render payload)
//
// Carries EXACTLY what HealthDashboardWidget renders — nothing else. The widget must
// never call ReadinessEngine.evaluate() itself (that both diverges from the app's
// verdict and races the shared hysteresis gate log — see SharedStore.appendVerdictLog).
// The app computes ReadinessResult once, projects the rendered fields into this struct,
// and writes it here; the widget only ever reads and displays it.
//
// Series are [Double?], not [Double]: Sparkline (TrendUI.swift) relies on nil to render
// a gap for a missing day rather than a false dip to zero — flattening to [Double] here
// would corrupt that gap rendering, so the optional is preserved through encoding.
struct WidgetProjection: Codable, Equatable {
    let truth: ReadinessStatus
    let flagCount: Int
    // From the same history.last point the engine evaluated (not the stored snapshot); nil = no reading.
    let rhr: Int?
    let hrv: Int?
    let sleepHours: Double?
    let rhrSeries: [Double?]
    let hrvSeries: [Double?]
    let sleepSeries: [Double?]
    /// When the projection was last written. NOT the day the verdict is for: a manual edit just after
    /// midnight re-evaluates cached history that still ends yesterday and stamps today's time on it.
    let updatedAt: Date
    /// The day (yyyy-MM-dd) of the last history point the engine evaluated, i.e. the day this verdict is
    /// for. nil on projections written before this field existed; the widget treats nil as stale.
    var verdictDayISO: String? = nil

    // Why the pill colour and the recommended action differ; nil = they agree (and for projections written
    // before this field existed, which decode it as nil).
    var divergenceReason: DivergenceReason? = nil

    /// Self-report gate (S1). false = today has not been rated or skipped on the phone, so the widget shows
    /// a neutral "Rate on iPhone to reveal" state instead of the verdict and values. nil (projections
    /// written before this field existed) and true both mean revealed.
    var todayRevealed: Bool? = nil

    /// A copy with the reveal state changed (used when a rating lands between refreshes).
    func with(todayRevealed: Bool?) -> WidgetProjection {
        var c = self
        c.todayRevealed = todayRevealed
        return c
    }

    /// The one place a projection is built, so every writer stamps the verdict day.
    static func make(readiness: ReadinessResult, snapshot: SharedHealthSnapshot, history: [DailyHealthPoint],
                     divergenceReason: DivergenceReason? = nil, todayRevealed: Bool? = nil) -> WidgetProjection {
        WidgetProjection(
            truth: readiness.truth,
            flagCount: readiness.flags.count,
            // From history.last (the day the engine evaluated), not the stored snapshot; nil = no reading.
            rhr: history.last?.restingHR.map { Int($0.rounded()) },
            hrv: history.last?.hrvMS.map { Int($0.rounded()) },
            sleepHours: history.last?.sleepHours,
            rhrSeries: DaySeries.aligned(history, days: 28) { $0.restingHR },
            hrvSeries: DaySeries.aligned(history, days: 28) { $0.hrvMS },
            sleepSeries: DaySeries.aligned(history, days: 28) { $0.sleepHours },
            updatedAt: snapshot.updatedAt,
            verdictDayISO: history.last?.dayISO,
            divergenceReason: divergenceReason,
            todayRevealed: todayRevealed
        )
    }
}

// MARK: - Self-report render rule (S1)
//
// Shared by the widget, the Watch app and the complications, which only ever see `todayRevealed` (the
// TRUE rated state: false whenever today is unrated, at any hour). The 04:00 night guard is applied here, at
// render time, so a projection written at 02:00 unrated is shown at 03:59 and withheld at 04:00.
enum SelfReportRevealRule {
    /// Local hour at which the morning gate starts (the app's rating sheet uses the same hour).
    static let selfReportGateStartHour = 4

    static func isNightWindow(_ date: Date, calendar: Calendar = .current) -> Bool {
        calendar.component(.hour, from: date) < selfReportGateStartHour
    }

    /// Withheld only when the state says unrated AND the gate has started for the date being rendered.
    static func isWithheld(todayRevealed: Bool?, at date: Date, calendar: Calendar = .current) -> Bool {
        todayRevealed == false && !isNightWindow(date, calendar: calendar)
    }

    /// The next local gate start strictly after `date`.
    static func nextGateStart(after date: Date, calendar: Calendar = .current) -> Date {
        calendar.nextDate(after: date, matching: DateComponents(hour: selfReportGateStartHour, minute: 0, second: 0),
                          matchingPolicy: .nextTime) ?? date.addingTimeInterval(86_400)
    }

    /// Timeline entry dates: now, the next midnight, and the gate starts, so the widget flips at 04:00 and
    /// ages at midnight without waiting for a refresh.
    static func timelineDates(now: Date, hasProjection: Bool, calendar: Calendar = .current) -> [Date] {
        var dates = WidgetFreshness.entryDates(now: now, hasProjection: hasProjection, calendar: calendar)
        guard hasProjection else { return dates }
        let midnight = WidgetFreshness.nextMidnight(after: now, calendar: calendar)
        for g in [nextGateStart(after: now, calendar: calendar), nextGateStart(after: midnight, calendar: calendar)]
        where !dates.contains(g) { dates.append(g) }
        return dates.sorted()
    }
}

// MARK: - Widget freshness
//
// The widget's verdict is "current" only when it is for the local day of the entry being rendered;
// otherwise it is "stale". Pure and shared (compiled into the widget extension and the app) so the rule,
// the timeline dates and the labels can be tested without the widget target.
enum WidgetFreshness {

    enum State: Equatable {
        /// No projection has ever been written.
        case none
        case current
        /// The verdict is not for the entry's day, or its day is unknown (a nil verdictDayISO).
        case stale
    }

    static func dayISO(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// `date` is the ENTRY's date, not now: a later entry renders against its own day.
    static func state(projection: WidgetProjection?, at date: Date, calendar: Calendar = .current) -> State {
        guard let projection else { return .none }
        guard let verdictDay = projection.verdictDayISO else { return .stale }
        return verdictDay == dayISO(date, calendar: calendar) ? .current : .stale
    }

    /// The next local midnight strictly after `date` (DST-safe: 23 and 25 hour days).
    static func nextMidnight(after date: Date, calendar: Calendar = .current) -> Date {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: date) ?? date.addingTimeInterval(86_400)
        return calendar.startOfDay(for: tomorrow)
    }

    /// Entry dates for the timeline: now, plus the next local midnight when there is something to age.
    static func entryDates(now: Date, hasProjection: Bool, calendar: Calendar = .current) -> [Date] {
        hasProjection ? [now, nextMidnight(after: now, calendar: calendar)] : [now]
    }

    /// "as of 9:41 PM" when current; "as of Mon 9:41 PM" when stale. The stale time is shown only when
    /// the last write was on the verdict's own day; otherwise it would date the verdict wrongly, so only
    /// the verdict's weekday is shown. With no verdict day (legacy projection) the last write is shown.
    static func asOfLabel(projection: WidgetProjection?, state: State, calendar: Calendar = .current,
                          locale: Locale = .current) -> String? {
        guard let projection else { return nil }
        let time = DateFormatter()
        time.locale = locale; time.timeZone = calendar.timeZone
        time.dateStyle = .none; time.timeStyle = .short
        let weekday = DateFormatter()
        weekday.locale = locale; weekday.timeZone = calendar.timeZone
        weekday.setLocalizedDateFormatFromTemplate("EEE")

        switch state {
        case .none:
            return nil
        case .current:
            return "as of \(time.string(from: projection.updatedAt))"
        case .stale:
            guard let verdictDay = projection.verdictDayISO else {
                return "as of \(weekday.string(from: projection.updatedAt)) \(time.string(from: projection.updatedAt))"
            }
            let parts = verdictDay.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
            else { return "as of \(time.string(from: projection.updatedAt))" }
            if dayISO(projection.updatedAt, calendar: calendar) == verdictDay {
                return "as of \(weekday.string(from: day)) \(time.string(from: projection.updatedAt))"
            }
            return "as of \(weekday.string(from: day))"
        }
    }
}

// MARK: - Verdict persistence scope
//
// ReadinessEngine.evaluate() upserts the verdict log (SharedStore.appendVerdictLog) into the
// slot for the WALL-CLOCK day, whatever day the evaluated history ends on. Callers that only
// want the returned ReadinessResult (the weekly summary re-evaluates past days on every
// SwiftUI body pass) wrap the call in `withSuppressedPersistence` so it never touches the log.
// The default is persist: the live sites and direct callers (tests) are unaffected.
//
// `nonisolated` because the app target defaults to MainActor and this is read from any isolation
// context. A synchronous `withValue` binding is visible at appendVerdictLog because evaluate()
// calls it synchronously, with no Task or thread hop in between.
nonisolated enum VerdictPersistence {
    @TaskLocal static var isSuppressed = false

    #if DEBUG
    /// DEBUG diagnostic hook (R1 replay). When bound, a SUPPRESSED appendVerdictLog hands the record it
    /// would have written to this box instead of dropping it. Writes nothing; nil (unbound) by default.
    final class Capture: @unchecked Sendable { var record: DailyVerdictRecord? }
    @TaskLocal static var capture: Capture? = nil
    #endif

    static func withSuppressedPersistence<T>(_ body: () throws -> T) rethrows -> T {
        try $isSuppressed.withValue(true) {
            try body()
        }
    }
}

// MARK: - App Group Store + Debug Hooks

enum SharedStore {
    static let appGroupID = "group.com.calabrese.healthdashboard"   // must match App Group in BOTH targets

    // Snapshot
    static let snapshotKey = "health.snapshot.v2"

    // Widget projection (dumb-mirror render payload; see WidgetProjection)
    static let widgetProjectionKey = "health.widgetProjection.v1"

    // Last attached Sleep Quality result, keyed by the history day it was computed for. The
    // composite is not a field of the engine's output, so without this the dashboard has none
    // until the first refresh of a launch (the tile would show a different metric meanwhile).
    static let sleepQualityKey = "health.sleepQuality.latest.v1"

    // History (28d preferred; fallback to legacy 7d key)
    static let historyKey7  = "health.history.7d.v1"     // legacy
    static let historyKey28 = "health.history.28d.v1"    // current

    // Manual
    static let manualKey = "health.readiness.manual.v3"

    // Body comp
    static let dxaKey = "health.bodycomp.dxa.scans.v1"
    static let measurementsKey = "health.bodycomp.measurements.v1"

    // Verdict history (hysteresis gate)
    static let verdictLogKey = "health.readiness.verdictLog.v1"
    private static let verdictLogMaxDays = 30

    // Per-night context tags (dateISO -> NightContextTag raw values). Capture/log only.
    static let nightContextKey = "health.readiness.nightContext.v1"
    private static let nightContextMaxDays = 60

    // Sleep-axis diagnostic log (side store for validation; not Watch-bound)
    static let sleepAxisLogKey = "health.sleep.axisLog.v1"
    private static let sleepAxisLogMaxDays = 30

    // Signal cutover (one-time baseline reset when a primary signal source changes —
    // e.g. RHR/HRV moving from Apple's all-day algorithms to sleep-window-derived values).
    static let signalCutoverVersionKey = "health.signal.version.v1"
    static let currentSignalVersion = 1

    static let debugEnabled: Bool = true
    private static let logger = Logger(subsystem: "com.calabrese.HealthDashboard", category: "SharedStore")

    private static func log(_ message: String) {
        guard debugEnabled else { return }
        logger.log("\(message, privacy: .public)")
    }

    private static func defaults() -> UserDefaults? {
        let d = UserDefaults(suiteName: appGroupID)
        if d == nil {
            log("❌ UserDefaults(suiteName:) returned nil for appGroupID=\(appGroupID)")
        }
        return d
    }

    static func checkAppGroupAccess(tag: String = "") -> Bool {
        let ok = (UserDefaults(suiteName: appGroupID) != nil)
        log("🔎 checkAppGroupAccess \(tag.isEmpty ? "" : "[\(tag)]") -> \(ok ? "OK" : "FAIL")")
        return ok
    }

    // MARK: Snapshot

    static func load() -> SharedHealthSnapshot {
        guard
            let d = defaults(),
            let data = d.data(forKey: snapshotKey),
            let decoded = try? JSONDecoder().decode(SharedHealthSnapshot.self, from: data)
        else {
            log("📥 load(snapshot) -> default (no data yet)")
            return SharedHealthSnapshot(
                restingHR: 65,
                hrv: 25,
                sleepHours: 8.9,
                sleepInBedHours: 0,
                updatedAt: .distantPast,
                stepsToday: 0,
                activeEnergyTodayKcal: 0,
                exerciseMinutesToday: 0,
                standHoursToday: 0,
                workoutCountToday: 0
            )
        }

        log("📥 load(snapshot) -> RHR=\(decoded.restingHR) HRV=\(decoded.hrv) Sleep=\(String(format: "%.1f", decoded.sleepHours)) InBed=\(String(format: "%.1f", decoded.sleepInBedHours)) updatedAt=\(decoded.updatedAt)")
        return decoded
    }

    static func save(_ snapshot: SharedHealthSnapshot) {
        guard let d = defaults() else { return }

        if let data = try? JSONEncoder().encode(snapshot) {
            d.set(data, forKey: snapshotKey)
            log("📤 save(snapshot) -> RHR=\(snapshot.restingHR) HRV=\(snapshot.hrv) Sleep=\(String(format: "%.1f", snapshot.sleepHours)) InBed=\(String(format: "%.1f", snapshot.sleepInBedHours)) updatedAt=\(snapshot.updatedAt)")
        } else {
            log("❌ save(snapshot) encode failed")
        }
    }

    // MARK: Widget Projection

    /// Returns nil if no projection has been written yet, or if the stored payload
    /// fails to decode. Deliberately does NOT fall back to a fabricated verdict —
    /// the widget must render an explicit "no data yet" state instead, never a guess.
    static func loadWidgetProjection() -> WidgetProjection? {
        guard
            let d = defaults(),
            let data = d.data(forKey: widgetProjectionKey),
            let decoded = try? JSONDecoder().decode(WidgetProjection.self, from: data)
        else {
            log("📥 load(widgetProjection) -> nil (no data yet)")
            return nil
        }

        log("📥 load(widgetProjection) -> truth=\(decoded.truth.rawValue) flags=\(decoded.flagCount) RHR=\(decoded.rhr.map(String.init) ?? "nil") HRV=\(decoded.hrv.map(String.init) ?? "nil") Sleep=\(decoded.sleepHours.map { String(format: "%.1f", $0) } ?? "nil") updatedAt=\(decoded.updatedAt)")
        return decoded
    }

    private struct StoredSleepQuality: Codable {
        let dayISO: String
        let result: SleepQualityResult
    }

    /// Persists the result the pipeline just attached, for `history.last`'s day.
    static func saveSleepQuality(_ result: SleepQualityResult?, dayISO: String?) {
        guard let d = defaults(), let result, let dayISO else { return }
        if let data = try? JSONEncoder().encode(StoredSleepQuality(dayISO: dayISO, result: result)) {
            d.set(data, forKey: sleepQualityKey)
        }
    }

    /// The stored result, only if it was computed for `dayISO` (never a previous day's).
    static func loadSleepQuality(forDayISO dayISO: String?) -> SleepQualityResult? {
        guard let dayISO,
              let data = defaults()?.data(forKey: sleepQualityKey),
              let stored = try? JSONDecoder().decode(StoredSleepQuality.self, from: data),
              stored.dayISO == dayISO else { return nil }
        return stored.result
    }

    static func saveWidgetProjection(_ projection: WidgetProjection) {
        guard let d = defaults() else { return }

        if let data = try? JSONEncoder().encode(projection) {
            d.set(data, forKey: widgetProjectionKey)
            log("📤 save(widgetProjection) -> truth=\(projection.truth.rawValue) flags=\(projection.flagCount) RHR=\(projection.rhr.map(String.init) ?? "nil") HRV=\(projection.hrv.map(String.init) ?? "nil") Sleep=\(projection.sleepHours.map { String(format: "%.1f", $0) } ?? "nil") updatedAt=\(projection.updatedAt)")
        } else {
            log("❌ save(widgetProjection) encode failed")
        }
    }

    // MARK: History

    static func loadHistory() -> [DailyHealthPoint] {
        guard let d = defaults() else {
            log("📥 load(history) -> [] (no data yet)")
            return []
        }

        // Prefer 28d storage; fallback to legacy 7d key
        let data28 = d.data(forKey: historyKey28)
        let data7  = d.data(forKey: historyKey7)

        if let data = data28, let decoded = try? JSONDecoder().decode([DailyHealthPoint].self, from: data) {
            let first = decoded.first?.dayISO ?? "nil"
            let last  = decoded.last?.dayISO ?? "nil"
            log("📥 load(history28) -> count=\(decoded.count) range=\(first)...\(last)")
            return decoded
        }

        if let data = data7, let decoded = try? JSONDecoder().decode([DailyHealthPoint].self, from: data) {
            let first = decoded.first?.dayISO ?? "nil"
            let last  = decoded.last?.dayISO ?? "nil"
            log("📥 load(history7) -> count=\(decoded.count) range=\(first)...\(last)")
            return decoded
        }

        log("📥 load(history) -> [] (no data yet)")
        return []
    }

    static func saveHistory(_ history: [DailyHealthPoint]) {
        guard let d = defaults() else { return }

        if let data = try? JSONEncoder().encode(history) {
            d.set(data, forKey: historyKey28)
            let first = history.first?.dayISO ?? "nil"
            let last  = history.last?.dayISO ?? "nil"
            log("📤 save(history28) -> count=\(history.count) range=\(first)...\(last)")
        } else {
            log("❌ save(history) encode failed")
        }
    }

    // MARK: Signal Cutover (one-time baseline reset)

    /// Checks whether the stored signal version matches `currentSignalVersion`. If not,
    /// the existing 28-day history is contaminated by the old signal source and is cleared
    /// so the baseline rebuilds from clean data. Idempotent — once the version is bumped,
    /// subsequent calls are a no-op until `currentSignalVersion` changes again.
    static func performSignalCutoverIfNeeded() {
        guard let d = defaults() else { return }

        let storedVersion = d.integer(forKey: signalCutoverVersionKey)
        guard storedVersion != currentSignalVersion else { return }

        d.removeObject(forKey: historyKey28)
        d.set(currentSignalVersion, forKey: signalCutoverVersionKey)

        log("🔄 Signal cutover: cleared contaminated history, baseline will rebuild over 28 days")
    }

    // MARK: Manual

    /// Pain/sick are valid only on the calendar day they were entered. A value entered on an earlier
    /// day, or an undated legacy value, is expired: the key is removed and `.default` returned. That
    /// removal is the only write this function ever makes.
    static func loadManual(now: Date = Date()) -> ManualReadinessInputs {
        guard
            let d = defaults(),
            let data = d.data(forKey: manualKey),
            let decoded = try? JSONDecoder().decode(ManualReadinessInputs.self, from: data)
        else {
            log("📥 load(manual) -> default")
            return .default
        }

        guard decoded.enteredDateISO == verdictDayFormatter.string(from: now) else {
            log("📥 load(manual) -> expired (entered \(decoded.enteredDateISO ?? "undated")), removed")
            d.removeObject(forKey: manualKey)
            return .default
        }

        log("📥 load(manual) -> pain=\(decoded.painLevel) sick=\(decoded.isSick)")
        return decoded
    }

    static func saveManual(_ manual: ManualReadinessInputs, now: Date = Date()) {
        guard let d = defaults() else { return }
        var manual = manual
        manual.enteredDateISO = verdictDayFormatter.string(from: now)

        if let data = try? JSONEncoder().encode(manual) {
            d.set(data, forKey: manualKey)
            log("📤 save(manual) -> pain=\(manual.painLevel) sick=\(manual.isSick)")
        } else {
            log("❌ save(manual) encode failed")
        }
    }

    // MARK: DXA

    static func loadDXAScans() -> [DXAScan] {
        guard
            let d = defaults(),
            let data = d.data(forKey: dxaKey),
            let decoded = try? JSONDecoder().decode([DXAScan].self, from: data)
        else {
            log("📥 load(dxa) -> [] (no data yet)")
            return []
        }

        let first = decoded.first?.dateISO ?? "nil"
        let last  = decoded.last?.dateISO ?? "nil"
        log("📥 load(dxa) -> count=\(decoded.count) range=\(first)...\(last)")
        return decoded
    }

    static func saveDXAScans(_ scans: [DXAScan]) {
        guard let d = defaults() else { return }

        if let data = try? JSONEncoder().encode(scans) {
            d.set(data, forKey: dxaKey)
            let first = scans.first?.dateISO ?? "nil"
            let last  = scans.last?.dateISO ?? "nil"
            log("📤 save(dxa) -> count=\(scans.count) range=\(first)...\(last)")
        } else {
            log("❌ save(dxa) encode failed")
        }
    }

    static func upsertDXAScan(_ scan: DXAScan) {
        var scans = loadDXAScans()
        if let idx = scans.firstIndex(where: { $0.dateISO == scan.dateISO }) {
            scans[idx] = scan
        } else {
            scans.append(scan)
        }
        scans.sort { $0.dateISO < $1.dateISO }
        saveDXAScans(scans)
    }

    static func deleteDXAScan(dateISO: String) {
        var scans = loadDXAScans()
        scans.removeAll(where: { $0.dateISO == dateISO })
        saveDXAScans(scans)
    }

    // MARK: Body Measurements

    static func loadBodyMeasurements() -> [BodyMeasurementEntry] {
        guard
            let d = defaults(),
            let data = d.data(forKey: measurementsKey),
            let decoded = try? JSONDecoder().decode([BodyMeasurementEntry].self, from: data)
        else {
            log("📥 load(measurements) -> [] (no data yet)")
            return []
        }

        let first = decoded.first?.dateISO ?? "nil"
        let last  = decoded.last?.dateISO ?? "nil"
        log("📥 load(measurements) -> count=\(decoded.count) range=\(first)...\(last)")
        return decoded
    }

    static func saveBodyMeasurements(_ entries: [BodyMeasurementEntry]) {
        guard let d = defaults() else { return }

        if let data = try? JSONEncoder().encode(entries) {
            d.set(data, forKey: measurementsKey)
            let first = entries.first?.dateISO ?? "nil"
            let last  = entries.last?.dateISO ?? "nil"
            log("📤 save(measurements) -> count=\(entries.count) range=\(first)...\(last)")
        } else {
            log("❌ save(measurements) encode failed")
        }
    }

    static func upsertBodyMeasurement(_ entry: BodyMeasurementEntry) {
        var entries = loadBodyMeasurements()
        if let idx = entries.firstIndex(where: { $0.dateISO == entry.dateISO }) {
            entries[idx] = entry
        } else {
            entries.append(entry)
        }
        entries.sort { $0.dateISO < $1.dateISO }
        saveBodyMeasurements(entries)
    }

    static func deleteBodyMeasurement(dateISO: String) {
        var entries = loadBodyMeasurements()
        entries.removeAll(where: { $0.dateISO == dateISO })
        saveBodyMeasurements(entries)
    }

    // MARK: Verdict Log (hysteresis)

    /// Returns the stored log sorted oldest → newest.
    static func loadVerdictLog() -> [DailyVerdictRecord] {
        guard
            let d = defaults(),
            let data = d.data(forKey: verdictLogKey),
            let decoded = try? JSONDecoder().decode([DailyVerdictRecord].self, from: data)
        else {
            log("📥 load(verdictLog) -> [] (no data yet)")
            return []
        }

        log("📥 load(verdictLog) -> count=\(decoded.count) last=\(decoded.last?.dateISO ?? "nil")")
        return decoded
    }

    /// F-54: one-line note on when a logged total stopped including the load term (the first record with
    /// signalScores.loadScored == false). `field` names the value the note is about (rawTotal, revealedTotal).
    /// One-line note on when preR1RawTruth started applying the illness floor (the first record with
    /// preR1Floored == true); records before it carry the unfloored value.
    static func preR1FloorNote(log: [DailyVerdictRecord]) -> String {
        guard let first = log.filter({ $0.preR1Floored == true }).map(\.dateISO).min() else {
            return "Note: no day logged with the floored preR1RawTruth yet; every preR1RawTruth so far is unfloored."
        }
        return "Note: preR1RawTruth applies the illness floor from \(first); earlier days do not."
    }

    static func loadScoringNote(field: String, log: [DailyVerdictRecord]) -> String {
        guard let first = log.filter({ $0.signalScores?.loadScored == false }).map(\.dateISO).min() else {
            return "Note: every \(field) so far includes the load term (no day logged under F-54 yet)."
        }
        return "Note: \(field) excludes the load term from \(first) (F-54); earlier days include it."
    }

    /// One dump line for a verdict-log record. Pure: formatting only, no stored state touched.
    static func verdictLogLine(_ e: DailyVerdictRecord) -> String {
        var flags: [String] = []
        if e.hrvDown10    { flags.append("hrvDown10") }
        if e.hrvDownTrend { flags.append("hrvDownTrend") }
        if e.hrvConcern   { flags.append("hrvConcern") }
        if e.rhrUp4       { flags.append("rhrUp4") }
        if e.sleepShort1  { flags.append("sleepShort1") }
        if e.tempUp03     { flags.append("tempUp03") }
        if e.rrUp10       { flags.append("rrUp10") }
        if e.sleepEffLow  { flags.append("sleepEffLow") }
        if e.sick         { flags.append("sick") }
        let flagStr   = flags.isEmpty ? "—" : flags.joined(separator: ",")
        let recovStr  = e.rawRecovery.map { String($0) } ?? "nil"
        let scoresStr: String
        if let sc = e.signalScores {
            scoresStr = "scores hrv=\(sc.hrv) rhr=\(sc.rhr) sleep=\(sc.sleep) \(sc.effScored == false ? "effOldRule" : "eff")=\(sc.sleepEff) temp=\(sc.temp) spo2=\(sc.spo2) rr=\(sc.rr) pain=\(sc.pain) sick=\(sc.sick) conv=\(sc.convergenceBonus) load=\(sc.loadMod)"
        } else {
            scoresStr = "scores n/a"
        }
        // R1 fields: appended only when present (older records carry neither).
        var r1: [String] = []
        if let c = e.tempCorroborated { r1.append("temp corr=\(c)") }
        if let p = e.preR1RawTruth { r1.append("preR1=\(p.rawValue)") }
        let r1Str = (r1.isEmpty ? "" : " | " + r1.joined(separator: " ")) + (e.illnessFloor == true ? " | floor" : "")
        // F-54: the old rule's verdict and total beside the live values (only on records that carry them).
        let oldRule = e.oldRuleTruth.map { t in " | oldRule=\(t.rawValue)/\(e.oldRuleTotal.map(String.init) ?? "n/a")" } ?? ""
        return "  \(e.dateISO) | \(e.rawTruth.rawValue) | total=\(e.rawTotal) | recovery=\(recovStr) | [\(flagStr)] | \(scoresStr)\(r1Str)\(oldRule)"
    }

    /// Prints a human-readable summary of the persisted verdict log to the console.
    /// Read-only: calls only loadVerdictLog(), touches no stored state.
    static func dumpVerdictLog() {
        let entries = loadVerdictLog()
        let first = entries.first?.dateISO ?? "—"
        let last  = entries.last?.dateISO  ?? "—"
        log("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        log("📋 VERDICT LOG — count=\(entries.count) range=\(first)…\(last)")
        log(preR1FloorNote(log: entries))   // preR1 changes meaning from that day
        for e in entries {
            log(verdictLogLine(e))
        }
        log("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
    }

    /// Counts from `dumpSubThresholdYellows`.
    struct SubThresholdYellowSummary: Equatable {
        var yellows = 0           // rawTruth == .yellow
        var recoveryYellows = 0   // ... and the load-stripped verdict is yellow too
        var loadOnly = 0          // rawTruth yellow, rawRecoveryTruth green (load-driven)
        var scoreOnly = 0         // recovery yellow with < 2 cluster flags: reached via the score sum
        var zeroFlag = 0          // scoreOnly with 0 flags: every signal under its own flag threshold
        var scoreOnlyDates: [String] = []
    }

    /// Read-only diagnostic (Phase 8 recon, query D). The log stores flags, not per-signal scores, so
    /// a recovery yellow with fewer than 2 cluster flags can only have come from the score path
    /// (recoveryScore <= -4). Flag count mirrors the engine's clusterCount; `rhrUp4` is the legacy
    /// log key for the engine's rhrUp3. Bounded by the 30-day log cap.
    @discardableResult
    static func dumpSubThresholdYellows() -> SubThresholdYellowSummary {
        let entries = loadVerdictLog()
        func flagCount(_ e: DailyVerdictRecord) -> Int {
            [e.hrvConcern, e.rhrUp4, e.sleepShort1, e.tempUp03 && (e.tempCorroborated ?? true), e.rrUp10, e.sick]   // S3: sleepEffLow is not counted
                .filter { $0 }.count
        }

        var s = SubThresholdYellowSummary()
        for e in entries where e.rawTruth == .yellow {
            s.yellows += 1
            guard e.rawRecoveryTruth == .yellow else { s.loadOnly += 1; continue }
            s.recoveryYellows += 1
            let n = flagCount(e)
            if n < 2 {
                s.scoreOnly += 1
                s.scoreOnlyDates.append(e.dateISO)
                if n == 0 { s.zeroFlag += 1 }
                log("  \(e.dateISO) flags=\(n) recovery=\(e.rawRecovery.map(String.init) ?? "nil") total=\(e.rawTotal)")
            }
        }
        log("🟨 SUB-THRESHOLD YELLOWS — log=\(entries.count) yellows=\(s.yellows) recoveryYellows=\(s.recoveryYellows) loadOnly=\(s.loadOnly) scoreOnly(<2 flags)=\(s.scoreOnly) zeroFlag=\(s.zeroFlag)")
        return s
    }

    // Main app's own bundle id (project.pbxproj PRODUCT_BUNDLE_IDENTIFIER for the
    // HealthDashboard target). The widget extension, watch app, and watch widget all
    // have distinct, differently-suffixed ids and fall through to the no-op branch.
    private static let mainAppBundleID = "com.calabrese.HealthDashboard"

    /// Upserts today's record and trims the log to the most recent 30 days.
    /// Always call with the *raw* computed verdict before the hysteresis gate is applied.
    ///
    /// Structurally main-app-only: the widget no longer calls ReadinessEngine.evaluate()
    /// (see WidgetProjection), but this guard closes the door so no other extension can
    /// reintroduce the same race by calling evaluate() directly.
    static func appendVerdictLog(_ record: DailyVerdictRecord) {
        guard Bundle.main.bundleIdentifier == mainAppBundleID else {
            log("⛔️ appendVerdictLog blocked — not the main app (bundleIdentifier=\(Bundle.main.bundleIdentifier ?? "nil"))")
            return
        }

        // Weekly-summary (and any other result-only) evaluations: no load, no upsert, no
        // trim, no UserDefaults write. See VerdictPersistence.
        if VerdictPersistence.isSuppressed {
            #if DEBUG
            VerdictPersistence.capture?.record = record
            #endif
            return
        }

        guard let d = defaults() else { return }

        var log_ = loadVerdictLog()

        // F-59: observers see the log as it stood before this write (the settled morning verdict).
        VerdictLogWriteHook.beforeUpsert?(record, log_, Date())

        // Upsert: replace existing entry for the same date, or append.
        if let idx = log_.firstIndex(where: { $0.dateISO == record.dateISO }) {
            log_[idx] = record
        } else {
            log_.append(record)
        }

        // Keep sorted oldest → newest; trim to cap.
        log_.sort { $0.dateISO < $1.dateISO }
        if log_.count > verdictLogMaxDays {
            log_ = Array(log_.suffix(verdictLogMaxDays))
        }

        if let data = try? JSONEncoder().encode(log_) {
            d.set(data, forKey: verdictLogKey)
            log("📤 save(verdictLog) -> count=\(log_.count) today=\(record.dateISO) rawTruth=\(record.rawTruth.rawValue) rawTotal=\(record.rawTotal)")
            #if DEBUG
            // The log above keeps only the LAST write per day; this keeps every write (observability only).
            recordVerdictWrite(record)
            #endif
            // Shadow verdict (observability only). Inherits the guards above: main app only, and
            // nothing when persistence is suppressed. Never reads or alters the live record.
            recordShadowVerdict(for: record, verdictLog: log_)
        } else {
            log("❌ save(verdictLog) encode failed")
        }
    }

    private static let verdictDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Walks backward day-by-day from `dateISO` (inclusive) counting how many
    /// consecutive days the given cluster flag was true. Stops at the first
    /// false or missing day. Returns 0 if `dateISO` itself isn't true.
    static func consecutiveDaysActive(
        flag keyPath: KeyPath<DailyVerdictRecord, Bool>,
        asOf dateISO: String,
        maxLookback: Int = 30
    ) -> Int {
        let byDate = Dictionary(uniqueKeysWithValues: loadVerdictLog().map { ($0.dateISO, $0) })

        guard let today = byDate[dateISO], today[keyPath: keyPath] else { return 0 }
        guard var cursor = verdictDayFormatter.date(from: dateISO) else { return 0 }

        let cal = Calendar.current
        var count = 0

        for _ in 0..<maxLookback {
            let iso = verdictDayFormatter.string(from: cursor)
            guard let record = byDate[iso], record[keyPath: keyPath] else { break }
            count += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }

        log("🔢 consecutiveDaysActive(asOf: \(dateISO)) -> \(count)")
        return count
    }

    // MARK: Night context tags

    /// Raw map dateISO -> tag raw values. Raw strings are kept as stored so a tag unknown to this
    /// build (e.g. written by a newer one) survives a read-modify-write.
    static func loadNightContext() -> [String: [String]] {
        guard let d = defaults(),
              let data = d.data(forKey: nightContextKey),
              let decoded = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return [:] }
        return decoded
    }

    static func nightContextTags(for date: Date = Date()) -> Set<NightContextTag> {
        let raw = loadNightContext()[verdictDayFormatter.string(from: date)] ?? []
        return Set(raw.compactMap(NightContextTag.init(rawValue:)))
    }

    static func setNightContextTag(_ tag: NightContextTag, on: Bool, for date: Date = Date()) {
        guard let d = defaults() else { return }
        var all = loadNightContext()
        let key = verdictDayFormatter.string(from: date)
        var tags = Set(all[key] ?? [])
        if on { tags.insert(tag.rawValue) } else { tags.remove(tag.rawValue) }
        all[key] = tags.isEmpty ? nil : tags.sorted()
        if all.count > nightContextMaxDays {
            for k in all.keys.sorted().dropLast(nightContextMaxDays) { all[k] = nil }
        }
        if let data = try? JSONEncoder().encode(all) { d.set(data, forKey: nightContextKey) }
    }

    // MARK: Sleep-axis diagnostic log

    /// Returns the stored sleep-axis log sorted oldest → newest.
    static func loadSleepAxisLog() -> [SleepAxisLogRecord] {
        guard
            let d = defaults(),
            let data = d.data(forKey: sleepAxisLogKey),
            let decoded = try? JSONDecoder().decode([SleepAxisLogRecord].self, from: data)
        else {
            log("📥 load(sleepAxisLog) -> [] (no data yet)")
            return []
        }
        log("📥 load(sleepAxisLog) -> count=\(decoded.count) last=\(decoded.last?.dateISO ?? "nil")")
        return decoded
    }

    /// Replaces the whole log with `records` (the backfill recomputes every day each run),
    /// sorted oldest → newest and trimmed to the cap.
    static func saveSleepAxisLog(_ records: [SleepAxisLogRecord]) {
        guard let d = defaults() else { return }
        var sorted = records.sorted { $0.dateISO < $1.dateISO }
        if sorted.count > sleepAxisLogMaxDays {
            sorted = Array(sorted.suffix(sleepAxisLogMaxDays))
        }
        if let data = try? JSONEncoder().encode(sorted) {
            d.set(data, forKey: sleepAxisLogKey)
            log("📤 save(sleepAxisLog) -> count=\(sorted.count) last=\(sorted.last?.dateISO ?? "nil")")
        } else {
            log("❌ save(sleepAxisLog) encode failed")
        }
    }

    // MARK: Debug Dump

    static func debugDump(tag: String = "") {
        guard debugEnabled else { return }

        let snap = load()
        let hist = loadHistory()
        let man  = loadManual()

        let first = hist.first?.dayISO ?? "nil"
        let last  = hist.last?.dayISO ?? "nil"

        log("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        log("🧾 DEBUG DUMP \(tag.isEmpty ? "" : "[\(tag)]")")
        log("AppGroup=\(appGroupID)")
        log("Snapshot: RHR=\(snap.restingHR) HRV=\(snap.hrv) Sleep=\(String(format: "%.1f", snap.sleepHours)) InBed=\(String(format: "%.1f", snap.sleepInBedHours)) updatedAt=\(snap.updatedAt)")
        log("History: count=\(hist.count) range=\(first)...\(last)")
        if let newest = hist.last {
            log("Newest day=\(newest.dayISO) RHR=\(newest.restingHR ?? -1) HRV=\(newest.hrvMS ?? -1) Sleep=\(newest.sleepHours ?? -1) InBed=\(newest.sleepInBedHours ?? -1) WristC=\(newest.wristTempDeltaC ?? -999)")
        }
        log("Manual: pain=\(man.painLevel) sick=\(man.isSick)")
        log("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
    }
}

// MARK: - Shadow verdict (red confirmation)
//
// A SHADOW of the live verdict that downgrades an unconfirmed one-night red to yellow, logged
// beside the live verdict so the two can be compared later. It changes nothing the user sees:
// ReadinessEngine.evaluate() and DailyVerdictRecord are untouched, and nothing but
// `dumpShadowVerdictLog` reads the shadow log.

enum RedConfirmation: String, Codable, Equatable {
    case confirmedSecondNight   // yesterday's load-stripped verdict was red too
    case severityOverride       // recovery score at or below ShadowTuning.redSeverityOverrideRecoveryScore
    case symptomConfirmed       // sick, or pain at/above the engine's pain-red level (today's Reality check)
    case loadDriven             // the live red came from load: the recovery-only verdict is not red
    case unconfirmed            // one night, no symptoms, not severe -> shadow downgrades to yellow
}

enum ShadowTuning {
    /// recoveryScore at or below this keeps a one-night red red. Same scale as `rawRecovery`.
    static let redSeverityOverrideRecoveryScore = -10
    /// Mirrors ReadinessTuning.painForceRedMinLevel (the engine's forceRed pain threshold). Kept as its
    /// own literal because this file is compiled into targets that don't include the engine; pinned to
    /// the engine constant by ReadinessTuningTests.
    static let painSymptomThreshold = 5
    /// Entries kept in the shadow log (one per day, newest kept).
    static let shadowLogRetentionDays = 365
}

enum ShadowVerdict {
    struct Result: Equatable {
        let verdict: ReadinessStatus
        let confirmation: RedConfirmation?
    }

    /// Pure: all inputs are passed in; nothing is read from any store. A nil input skips its check.
    static func resolve(
        rawTruth: ReadinessStatus,
        rawRecoveryTruth: ReadinessStatus?,
        rawRecovery: Int?,
        isSick: Bool,
        painLevel: Int?,
        priorDayRecoveryTruth: ReadinessStatus?
    ) -> Result {
        // 1. Not red: the shadow equals the live verdict.
        guard rawTruth == .red else { return Result(verdict: rawTruth, confirmation: nil) }

        // 2. Red that recovery alone would not have produced: load-driven, left red.
        if let recovery = rawRecoveryTruth, recovery != .red {
            return Result(verdict: .red, confirmation: .loadDriven)
        }
        // 3. Symptoms entered today.
        if isSick || (painLevel ?? 0) >= ShadowTuning.painSymptomThreshold {
            return Result(verdict: .red, confirmation: .symptomConfirmed)
        }
        // 4. Second consecutive red night (yesterday exactly, load-stripped verdict).
        if priorDayRecoveryTruth == .red {
            return Result(verdict: .red, confirmation: .confirmedSecondNight)
        }
        // 5. Severe enough to stand alone.
        if let score = rawRecovery, score <= ShadowTuning.redSeverityOverrideRecoveryScore {
            return Result(verdict: .red, confirmation: .severityOverride)
        }
        // 6. Unconfirmed one-night red.
        return Result(verdict: .yellow, confirmation: .unconfirmed)
    }
}

struct ShadowVerdictRecord: Codable, Equatable {
    let dateISO: String
    let rawTruth: ReadinessStatus
    let rawRecoveryTruth: ReadinessStatus?
    let rawTotal: Int
    let rawRecovery: Int?

    // Cluster flags as logged by the live record (`rhrUp3` is the live record's legacy `rhrUp4`).
    let hrvDown10: Bool
    let hrvDownTrend: Bool
    let hrvConcern: Bool
    let rhrUp3: Bool
    let sleepShort1: Bool
    let tempUp03: Bool
    let rrUp10: Bool
    let sleepEffLow: Bool
    let sick: Bool

    /// Yesterday's load-stripped verdict (dateISO - 1 exactly); nil when yesterday is not in the log.
    let priorDayRecoveryTruth: ReadinessStatus?
    /// Reality-check pain level, recorded only for today's own write; nil for backfilled and past-date entries.
    let painLevel: Int?

    let shadowVerdict: ReadinessStatus
    let redConfirmation: RedConfirmation?

    init(
        dateISO: String,
        rawTruth: ReadinessStatus,
        rawRecoveryTruth: ReadinessStatus?,
        rawTotal: Int,
        rawRecovery: Int?,
        hrvDown10: Bool, hrvDownTrend: Bool, hrvConcern: Bool, rhrUp3: Bool, sleepShort1: Bool,
        tempUp03: Bool, rrUp10: Bool, sleepEffLow: Bool, sick: Bool,
        priorDayRecoveryTruth: ReadinessStatus?,
        painLevel: Int?,
        shadowVerdict: ReadinessStatus,
        redConfirmation: RedConfirmation?
    ) {
        self.dateISO = dateISO
        self.rawTruth = rawTruth
        self.rawRecoveryTruth = rawRecoveryTruth
        self.rawTotal = rawTotal
        self.rawRecovery = rawRecovery
        self.hrvDown10 = hrvDown10
        self.hrvDownTrend = hrvDownTrend
        self.hrvConcern = hrvConcern
        self.rhrUp3 = rhrUp3
        self.sleepShort1 = sleepShort1
        self.tempUp03 = tempUp03
        self.rrUp10 = rrUp10
        self.sleepEffLow = sleepEffLow
        self.sick = sick
        self.priorDayRecoveryTruth = priorDayRecoveryTruth
        self.painLevel = painLevel
        self.shadowVerdict = shadowVerdict
        self.redConfirmation = redConfirmation
    }

    private enum CodingKeys: String, CodingKey {
        case dateISO, rawTruth, rawRecoveryTruth, rawTotal, rawRecovery
        case hrvDown10, hrvDownTrend, hrvConcern, rhrUp3, sleepShort1, tempUp03, rrUp10, sleepEffLow, sick
        case priorDayRecoveryTruth, painLevel, shadowVerdict, redConfirmation
    }

    /// Tolerant like DailyVerdictRecord: only the identifying and verdict fields are required;
    /// every optional or flag key may be absent (older or newer payloads) without failing the decode.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dateISO = try c.decode(String.self, forKey: .dateISO)
        rawTruth = try c.decode(ReadinessStatus.self, forKey: .rawTruth)
        rawTotal = try c.decode(Int.self, forKey: .rawTotal)
        shadowVerdict = try c.decode(ReadinessStatus.self, forKey: .shadowVerdict)
        rawRecoveryTruth = try c.decodeIfPresent(ReadinessStatus.self, forKey: .rawRecoveryTruth)
        rawRecovery = try c.decodeIfPresent(Int.self, forKey: .rawRecovery)
        hrvDown10 = try c.decodeIfPresent(Bool.self, forKey: .hrvDown10) ?? false
        hrvDownTrend = try c.decodeIfPresent(Bool.self, forKey: .hrvDownTrend) ?? false
        hrvConcern = try c.decodeIfPresent(Bool.self, forKey: .hrvConcern) ?? false
        rhrUp3 = try c.decodeIfPresent(Bool.self, forKey: .rhrUp3) ?? false
        sleepShort1 = try c.decodeIfPresent(Bool.self, forKey: .sleepShort1) ?? false
        tempUp03 = try c.decodeIfPresent(Bool.self, forKey: .tempUp03) ?? false
        rrUp10 = try c.decodeIfPresent(Bool.self, forKey: .rrUp10) ?? false
        sleepEffLow = try c.decodeIfPresent(Bool.self, forKey: .sleepEffLow) ?? false
        sick = try c.decodeIfPresent(Bool.self, forKey: .sick) ?? false
        priorDayRecoveryTruth = try c.decodeIfPresent(ReadinessStatus.self, forKey: .priorDayRecoveryTruth)
        painLevel = try c.decodeIfPresent(Int.self, forKey: .painLevel)
        // An unknown confirmation case from a newer build must not poison the whole log.
        redConfirmation = (try? c.decodeIfPresent(RedConfirmation.self, forKey: .redConfirmation)) ?? nil
    }
}

extension SharedStore {

    static let shadowVerdictLogKey = "health.readiness.shadowVerdictLog.v1"

    /// What is stored under the shadow key. "Absent" and "undecodable" must never be conflated:
    /// writing over undecodable bytes would destroy a log that a newer or fixed build could still read.
    private enum ShadowLogState {
        case absent
        case loaded([ShadowVerdictRecord])
        case undecodable
    }

    private static func shadowLogState() -> ShadowLogState {
        guard let d = defaults() else { return .undecodable }   // no store: write nothing
        guard let data = d.data(forKey: shadowVerdictLogKey) else { return .absent }
        guard let decoded = try? JSONDecoder().decode([ShadowVerdictRecord].self, from: data) else { return .undecodable }
        return .loaded(decoded)
    }

    /// Sorted oldest -> newest. Empty when the key is absent or undecodable (use for reading only).
    static func loadShadowVerdictLog() -> [ShadowVerdictRecord] {
        if case .loaded(let entries) = shadowLogState() { return entries }
        return []
    }

    private static func isoDay(offsetFrom dateISO: String, days: Int) -> String? {
        guard let date = verdictDayFormatter.date(from: dateISO),
              let shifted = Calendar.current.date(byAdding: .day, value: days, to: date) else { return nil }
        return verdictDayFormatter.string(from: shifted)
    }

    private static func shadowRecord(
        from record: DailyVerdictRecord,
        in verdictLog: [DailyVerdictRecord],
        painLevel: Int?
    ) -> ShadowVerdictRecord {
        let prior: ReadinessStatus? = isoDay(offsetFrom: record.dateISO, days: -1).flatMap { yesterdayISO in
            verdictLog.first(where: { $0.dateISO == yesterdayISO })?.rawRecoveryTruth
        }
        let result = ShadowVerdict.resolve(
            rawTruth: record.rawTruth,
            rawRecoveryTruth: record.rawRecoveryTruth,
            rawRecovery: record.rawRecovery,
            isSick: record.sick,
            painLevel: painLevel,
            priorDayRecoveryTruth: prior
        )
        return ShadowVerdictRecord(
            dateISO: record.dateISO,
            rawTruth: record.rawTruth,
            rawRecoveryTruth: record.rawRecoveryTruth,
            rawTotal: record.rawTotal,
            rawRecovery: record.rawRecovery,
            hrvDown10: record.hrvDown10,
            hrvDownTrend: record.hrvDownTrend,
            hrvConcern: record.hrvConcern,
            rhrUp3: record.rhrUp4,
            sleepShort1: record.sleepShort1,
            tempUp03: record.tempUp03,
            rrUp10: record.rrUp10,
            sleepEffLow: record.sleepEffLow,
            sick: record.sick,
            priorDayRecoveryTruth: prior,
            painLevel: painLevel,
            shadowVerdict: result.verdict,
            redConfirmation: result.confirmation
        )
    }

    private static func saveShadowVerdictLog(_ entries: [ShadowVerdictRecord]) {
        guard let d = defaults() else { return }
        var kept = entries.sorted { $0.dateISO < $1.dateISO }
        if kept.count > ShadowTuning.shadowLogRetentionDays {
            kept = Array(kept.suffix(ShadowTuning.shadowLogRetentionDays))
        }
        if let data = try? JSONEncoder().encode(kept) {
            d.set(data, forKey: shadowVerdictLogKey)
        } else {
            log("❌ save(shadowVerdictLog) encode failed")
        }
    }

    /// One-time: when the shadow log is empty, derive an entry from every record in the verdict log.
    /// Entries use the record's `sick` flag and a nil painLevel (the pain level was not logged).
    /// Runs only when the key is ABSENT. A present key, even an empty or undecodable one, is left alone.
    static func backfillShadowVerdictLogIfEmpty() {
        switch shadowLogState() {
        case .absent: break
        case .loaded: return
        case .undecodable:
            log("❌ shadowVerdictLog undecodable — backfill skipped, nothing written")
            return
        }
        let verdictLog = loadVerdictLog()
        guard !verdictLog.isEmpty else { return }
        saveShadowVerdictLog(verdictLog.map { shadowRecord(from: $0, in: verdictLog, painLevel: nil) })
        log("🌓 shadowVerdictLog backfilled from verdictLog -> count=\(verdictLog.count)")
    }

    /// Called from appendVerdictLog after the live record is saved. Upserts today's shadow entry.
    fileprivate static func recordShadowVerdict(
        for record: DailyVerdictRecord,
        verdictLog: [DailyVerdictRecord],
        now: Date = Date()
    ) {
        backfillShadowVerdictLogIfEmpty()
        guard case .loaded(var entries) = shadowLogState() else {
            log("❌ shadowVerdictLog undecodable — shadow write skipped, nothing written")
            return
        }
        // Reality-check pain describes today only; the live engine always writes today's slot, but a
        // record for any other date must not be stamped with today's pain.
        let isToday = record.dateISO == verdictDayFormatter.string(from: now)
        let entry = shadowRecord(from: record, in: verdictLog, painLevel: isToday ? loadManual().painLevel : nil)
        if let idx = entries.firstIndex(where: { $0.dateISO == entry.dateISO }) {
            guard entries[idx] != entry else { return }   // unchanged: no write
            entries[idx] = entry
        } else {
            entries.append(entry)
        }
        saveShadowVerdictLog(entries)
    }

    /// One line per entry: date | rawTruth | recoveryTruth | shadow | confirmation | total | recovery | [flags].
    /// Read-only. Returns the lines (also printed) so the format can be tested.
    @discardableResult
    static func dumpShadowVerdictLog() -> [String] {
        let entries = loadShadowVerdictLog()
        var lines: [String] = []
        for e in entries {
            var flags: [String] = []
            if e.hrvDown10    { flags.append("hrvDown10") }
            if e.hrvDownTrend { flags.append("hrvDownTrend") }
            if e.hrvConcern   { flags.append("hrvConcern") }
            if e.rhrUp3       { flags.append("rhrUp3") }
            if e.sleepShort1  { flags.append("sleepShort1") }
            if e.tempUp03     { flags.append("tempUp03") }
            if e.rrUp10       { flags.append("rrUp10") }
            if e.sleepEffLow  { flags.append("sleepEffLow") }
            if e.sick         { flags.append("sick") }
            lines.append([
                e.dateISO,
                e.rawTruth.rawValue,
                e.rawRecoveryTruth?.rawValue ?? "nil",
                e.shadowVerdict.rawValue,
                e.redConfirmation?.rawValue ?? "—",
                "total=\(e.rawTotal)",
                "recovery=\(e.rawRecovery.map(String.init) ?? "nil")",
                "[\(flags.isEmpty ? "—" : flags.joined(separator: ","))]"
            ].joined(separator: " | "))
        }
        log("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        log("🌓 SHADOW VERDICT LOG — count=\(entries.count)")
        for l in lines { log("  \(l)") }
        log("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        return lines
    }
}

#if DEBUG
// MARK: - Verdict write history (DEBUG only)
//
// The verdict log upserts by day, so an earlier write (a green at 6:49 AM) is gone once a later one
// replaces it. This keeps one line per write, newest last, capped at 200. Write-only observability:
// nothing reads it back into a verdict, and the engine is untouched (the hook is in appendVerdictLog).

struct VerdictWriteEntry: Codable, Equatable {
    let date: Date
    let dateISO: String
    let rawTruth: String
    let rawRecoveryTruth: String
    let flags: [String]
    let recovery: Int?
    let total: Int
    /// Stored manual pain for today (0 when none, or expired).
    let pain: Int
    /// The `sick` the evaluation ran with (the record's own flag).
    let sick: Bool
    /// F-54: the day's load term (the record's signalScores.loadMod). Not in `total` from F-54 on. nil = older entry.
    var loadMod: Int? = nil
}

enum VerdictWriteHistory {
    static let cap = 200

    /// Pure: appends and keeps the newest `cap`.
    static func appended(_ existing: [VerdictWriteEntry], _ entry: VerdictWriteEntry, cap: Int = cap) -> [VerdictWriteEntry] {
        let all = existing + [entry]
        return all.count > cap ? Array(all.suffix(cap)) : all
    }

    /// True when `new` carries the same verdict content as `last` (time ignored).
    static func sameContent(_ last: VerdictWriteEntry, _ new: VerdictWriteEntry) -> Bool {
        last.dateISO == new.dateISO && last.rawTruth == new.rawTruth
            && last.rawRecoveryTruth == new.rawRecoveryTruth && last.flags == new.flags
            && last.recovery == new.recovery && last.total == new.total
            && last.pain == new.pain && last.sick == new.sick && last.loadMod == new.loadMod
    }

    /// Appends only when the entry differs from the last history entry FOR THE SAME DATE; otherwise unchanged.
    static func appendingIfChanged(_ existing: [VerdictWriteEntry], _ entry: VerdictWriteEntry, cap: Int = cap) -> [VerdictWriteEntry] {
        if let last = existing.last(where: { $0.dateISO == entry.dateISO }), sameContent(last, entry) { return existing }
        return appended(existing, entry, cap: cap)
    }

    /// Entries for the newest `count` distinct dates (all of that date's entries), order preserved.
    static func lastDates(_ entries: [VerdictWriteEntry], count: Int) -> [VerdictWriteEntry] {
        let keep = Set(Set(entries.map(\.dateISO)).sorted().suffix(count))
        return entries.filter { keep.contains($0.dateISO) }
    }

    static func entry(for record: DailyVerdictRecord, pain: Int, at date: Date) -> VerdictWriteEntry {
        var flags: [String] = []
        if record.hrvDown10    { flags.append("hrvDown10") }
        if record.hrvDownTrend { flags.append("hrvDownTrend") }
        if record.hrvConcern   { flags.append("hrvConcern") }
        if record.rhrUp4       { flags.append("rhrUp4") }
        if record.sleepShort1  { flags.append("sleepShort1") }
        if record.tempUp03     { flags.append("tempUp03") }
        if record.rrUp10       { flags.append("rrUp10") }
        if record.sleepEffLow  { flags.append("sleepEffLow") }
        if record.sick         { flags.append("sick") }
        return VerdictWriteEntry(
            date: date, dateISO: record.dateISO,
            rawTruth: record.rawTruth.rawValue, rawRecoveryTruth: record.rawRecoveryTruth.rawValue,
            flags: flags, recovery: record.rawRecovery, total: record.rawTotal,
            pain: pain, sick: record.sick, loadMod: record.signalScores?.loadMod)
    }

    /// `2026-12-04 06:49:12 EST | 2026-12-04 | raw=green recoveryTruth=green | recovery=-1 total=-1 | [—] | manual pain=0 sick=false`
    static func line(_ e: VerdictWriteEntry, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        return "  \(f.string(from: e.date)) | \(e.dateISO) | raw=\(e.rawTruth) recoveryTruth=\(e.rawRecoveryTruth)"
            + " | recovery=\(e.recovery.map(String.init) ?? "nil") total=\(e.total) load=\(e.loadMod.map(String.init) ?? "n/a")"
            + " | [\(e.flags.isEmpty ? "—" : e.flags.joined(separator: ","))]"
            + " | manual pain=\(e.pain) sick=\(e.sick)"
    }
}

extension SharedStore {
    static let verdictWriteHistoryKey = "health.readiness.verdictWriteHistory.v1"

    static func loadVerdictWriteHistory() -> [VerdictWriteEntry] {
        guard let d = defaults(), let data = d.data(forKey: verdictWriteHistoryKey),
              let decoded = try? JSONDecoder().decode([VerdictWriteEntry].self, from: data) else { return [] }
        return decoded
    }

    /// Pain as stored for today, read without side effects (loadManual removes an expired value; this must not).
    private static func storedPainForToday(now: Date) -> Int {
        guard let d = defaults(), let data = d.data(forKey: manualKey),
              let m = try? JSONDecoder().decode(ManualReadinessInputs.self, from: data),
              m.enteredDateISO == verdictDayFormatter.string(from: now) else { return 0 }
        return m.painLevel
    }

    /// Called by appendVerdictLog after a write that was actually stored.
    static func recordVerdictWrite(_ record: DailyVerdictRecord, now: Date = Date()) {
        guard let d = defaults() else { return }
        let e = VerdictWriteHistory.entry(for: record, pain: storedPainForToday(now: now), at: now)
        let existing = loadVerdictWriteHistory()
        let updated = VerdictWriteHistory.appendingIfChanged(existing, e)
        guard updated != existing else { return }
        if let data = try? JSONEncoder().encode(updated) { d.set(data, forKey: verdictWriteHistoryKey) }
    }

    /// Dump: the writes for the last 3 dates only, oldest first. Read-only; returns the lines for tests.
    @discardableResult
    static func dumpVerdictWriteHistory(dates: Int = 3) -> [String] {
        printWriteHistory(VerdictWriteHistory.lastDates(loadVerdictWriteHistory(), count: dates),
                          header: "last \(dates) date(s)")
    }

    /// Everything stored (up to the cap), oldest first. Not called by the dump; call it by hand when needed.
    @discardableResult
    static func dumpAllVerdictWriteHistory() -> [String] {
        printWriteHistory(loadVerdictWriteHistory(), header: "all")
    }

    private static func printWriteHistory(_ entries: [VerdictWriteEntry], header: String) -> [String] {
        let lines = entries.map { VerdictWriteHistory.line($0) }
        log("✍️ VERDICT WRITE HISTORY (\(header)) — \(entries.count) write(s), newest last (cap \(VerdictWriteHistory.cap))")
        for l in lines { log(l) }
        return lines
    }
}
#endif
