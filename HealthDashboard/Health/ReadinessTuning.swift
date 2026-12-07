import Foundation

/// Named thresholds for the readiness engine. Each name says what the value separates.
enum ReadinessTuning {

    // MARK: Efficiency guards (ReadinessEngine.efficiency)
    static let effMinAsleepHours = 3.0
    static let effMinInBedHours = 4.0
    /// In-bed must exceed asleep by at least this (~5 min).
    static let effMinGapHours = 0.08
    static let effMaxGapHours = 2.0
    static let effClampMax = 1.2

    // MARK: Baseline window and plausibility
    static let baselineMaxDays = 28
    static let rhrPlausibleMin = 35.0
    static let rhrPlausibleMax = 110.0
    static let hrvPlausibleMin = 5.0
    static let hrvPlausibleMax = 250.0
    /// Wrist-temp baseline needs at least this many samples.
    static let tempBaselineMinSamples = 3

    // MARK: HRV score bands (fractional delta vs baseline median)
    static let hrvBandNeutralLow = -0.05
    static let hrvBandNeutralHigh = 0.08
    static let hrvBandMinus1Floor = -0.12
    static let hrvBandMinus2Floor = -0.30
    static let hrvBandPlus1Ceiling = 0.20
    /// A single-day HRV score never goes below this.
    static let hrvSingleDayFloor = -1

    // MARK: RHR score bands (bpm vs baseline)
    static let rhrBandNeutralBpm = 2.0
    static let rhrBand1Bpm = 4.0
    static let rhrBand2Bpm = 6.0

    // MARK: Other score bands
    /// Efficiency delta at or above this → no penalty.
    static let effScorePenaltyDrop = -0.04
    static let tempBandNeutral = 0.2
    static let tempBand1 = 0.4
    static let tempBand2 = 0.7
    static let spo2Band1Drop = 1.0
    static let spo2Band2Drop = 2.0
    static let rrScoreBand1 = 1.0
    static let rrScoreBand2 = 2.0
    static let painInputMax = 10
    static let painBandNone = 2
    static let painBand1 = 4
    static let painBand2 = 6
    static let sickPenalty = -4

    // MARK: Load (ratios vs baseline median)
    static let trimpRatioMinus3 = 2.0
    static let trimpRatioMinus2 = 1.5
    static let trimpRatioMinus1 = 1.2
    static let energyRatioMinus2 = 1.5
    static let energyRatioMinus1 = 1.2
    static let minutesRatioMinus2 = 1.5
    static let minutesAddMinus2 = 30.0
    static let minutesRatioMinus1 = 1.2
    static let minutesAddMinus1 = 15.0
    static let activityHighRatio = 1.25

    // MARK: Cluster flags
    /// hrvDown10 fires at or below this fractional delta. (Stored log key stays `hrvDown10`.)
    static let hrvDownClusterPct = -0.10
    static let hrvTrendMinDropPct = 0.15
    /// Stored log key stays `rhrUp4`.
    static let rhrUpClusterBpm = 3.0
    static let tempUpClusterC = 0.3
    /// R1: an uncorroborated temp rise at or above this is a visible watch (message, push block).
    static let tempWatchMagnitudeC = 0.7
    /// R1: consecutive calendar days at or above `tempWatchMagnitudeC` that corroborate temp on their own.
    static let tempSustainDays = 3
    /// R1: a sick flag in the verdict log on any of this many previous days corroborates temp.
    static let tempSickCorroborationDays = 3
    static let rrSmoothingDays = 2
    static let rrUpClusterDelta = 1.0
    static let sleepEffLowDrop = -0.10

    // MARK: Convergence, forcing, cutoffs
    static let convergenceMinClusters = 3
    static let convergencePenalty = -1
    static let forceYellowClusters = 2
    static let forceRedClusters = 3
    /// Pain at or above this (with recovery at or below `painForceRedRecoveryMax`) forces red.
    /// ShadowTuning.painSymptomThreshold is a separate literal pinned to this by a test.
    static let painForceRedMinLevel = 5
    static let painForceRedRecoveryMax = -4
    static let yellowTotalCutoff = -4
    static let redTotalCutoff = -7
    static let painActionRedMinLevel = 7

    // MARK: Push permission
    static let pushMaxPain = 2
    static let pushMinLoadMod = -1

    // MARK: Output sizing
    static let maxFlags = 6
    static let maxDrivers = 3

    // MARK: Confidence
    static let confMinHighTrust = 2
    static let confMinCore = 3
    static let confHighHighTrust = 3
    static let confHighCore = 5
    static let confHighAgreement = 2

    // MARK: Sleep need (R3)
    /// Stated nightly sleep need. The single sleep reference for score, tile, row and flags.
    static let sleepNeedHours = 7.5
    /// Short by ≤ this → sleepScore 0.
    static let sleepNoPenaltyMaxShortHours = 0.5
    /// Short by ≤ this → −1.
    static let sleepMinus1MaxShortHours = 1.5
    /// Short by ≤ this → −2; beyond → −3.
    static let sleepMinus2MaxShortHours = 2.5
    /// +1 recovery-night promotion when asleep > need + margin.
    static let sleepRecoveryNightMarginHours = 1.0
    /// sleepShort1 cluster flag when asleep ≤ need − gap.
    static let sleepShort1GapHours = 1.0
}
