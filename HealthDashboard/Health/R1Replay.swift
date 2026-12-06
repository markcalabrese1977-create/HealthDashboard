#if DEBUG
import Foundation

// R1 replay diagnostic (DEBUG only, read-only). Replays the engine over the stored history and prints,
// per day, what R1's temp-corroboration variants would have done. Stores nothing, changes no verdict.

extension ReadinessTuning {
    static let tempWatchMagnitudeC = 0.7
    static let tempSustainDays = 3
    static let tempSickCorroborationDays = 3
}

enum R1Replay {
    /// Set once the launch's replay has run (the dump runs once per app launch).
    static var hasRun = false

    struct Inputs: Equatable {
        var recovery: Int
        var loadMod: Int
        var hrvConcern: Bool
        var hrvDown10: Bool
        var rhrUp3: Bool
        var sleepShort1: Bool
        var tempUp03: Bool
        var rrUp10: Bool
        var sleepEffLow: Bool
        var sick: Bool
        var pain: Int
    }

    struct Day {
        let dateISO: String
        let baselineDays: Int
        let tempDelta: Double?
        let rhrDelta: Double?
        let rrDelta: Double?
        let replayed: DailyVerdictRecord
        let logged: DailyVerdictRecord?
    }

    struct Variant: Equatable {
        var recovery: Int
        var verdict: ReadinessStatus
        var tempZeroed: Bool
        var changed: Bool
        var pushIfWatchNeverBlocks: Bool
        var pushIfWatchBlocksAtMagnitude: Bool
    }

    struct Row {
        var dateISO: String
        var baselineDays: Int
        var lowBaseline: Bool
        var tempDelta: Double?
        var rhrDelta: Double?
        var rrDelta: Double?
        var tempScore: Int
        var tempScoreFromDelta: Int
        var tempUp03: Bool
        var rhrUp3: Bool
        var rrUp10: Bool
        var tempStreak: Int
        var sick: Bool
        var sickWithin: Bool
        var loggedTruth: ReadinessStatus?
        var loggedRecovery: Int?
        var replayedRecovery: Int
        var replayedTruth: ReadinessStatus
        var recoveryMismatch: Bool?       // nil = day not logged
        var selfCheckOK: Bool
        var pushActual: Bool
        var a: Variant?                   // nil when the self-check failed (counterfactuals withheld)
        var b: Variant?
        var c: Variant?
    }

    // MARK: Pure pieces

    static func tempScore(fromDelta d: Double?) -> Int {
        guard let d else { return 0 }
        if abs(d) <= ReadinessTuning.tempBandNeutral { return 0 }
        if d > ReadinessTuning.tempBandNeutral && d <= ReadinessTuning.tempBand1 { return -1 }
        if d > ReadinessTuning.tempBand1 && d <= ReadinessTuning.tempBand2 { return -2 }
        if d > ReadinessTuning.tempBand2 { return -3 }
        return 0   // elevation only: a negative delta beyond the neutral band scores 0
    }

    static func clusterCount(_ i: Inputs) -> Int {
        [i.hrvConcern, i.rhrUp3, i.sleepShort1, i.tempUp03, i.rrUp10, i.sleepEffLow, i.sick]
            .filter { $0 }.count
    }

    /// The engine's verdictFor() / forceRed logic, mirrored for counterfactuals.
    static func verdict(_ i: Inputs) -> ReadinessStatus {
        let cc = clusterCount(i)
        let forceYellow = cc >= ReadinessTuning.forceYellowClusters
        let forceRed = cc >= ReadinessTuning.forceRedClusters
            || (i.sick && (i.hrvDown10 || i.rhrUp3 || i.tempUp03 || i.sleepShort1 || i.rrUp10))
            || (i.pain >= ReadinessTuning.painForceRedMinLevel && i.recovery <= ReadinessTuning.painForceRedRecoveryMax)
        let total = i.recovery + i.loadMod
        var v: ReadinessStatus
        if total <= ReadinessTuning.redTotalCutoff { v = .red }
        else if cc >= ReadinessTuning.forceYellowClusters || total <= ReadinessTuning.yellowTotalCutoff { v = .yellow }
        else { v = .green }
        if forceRed { v = .red } else if forceYellow, v != .red { v = .yellow }
        return v
    }

    static func inputs(from r: DailyVerdictRecord, pain: Int = 0) -> Inputs? {
        guard let rec = r.rawRecovery, let s = r.signalScores else { return nil }
        return Inputs(recovery: rec, loadMod: s.loadMod, hrvConcern: r.hrvConcern, hrvDown10: r.hrvDown10,
                      rhrUp3: r.rhrUp4, sleepShort1: r.sleepShort1, tempUp03: r.tempUp03, rrUp10: r.rrUp10,
                      sleepEffLow: r.sleepEffLow, sick: r.sick, pain: pain)
    }

    /// Temp score and tempUp03 removed; convergence bonus, cluster count and force rules follow.
    static func zeroingTemp(_ i: Inputs, tempScore: Int, convergenceBonus: Int) -> Inputs {
        var j = i
        j.tempUp03 = false
        let newBonus = clusterCount(j) >= ReadinessTuning.convergenceMinClusters ? ReadinessTuning.convergencePenalty : 0
        j.recovery = i.recovery - tempScore - convergenceBonus + newBonus
        return j
    }

    static func pushAllowed(_ i: Inputs, verdict: ReadinessStatus, ignoringTemp: Bool) -> Bool {
        verdict == .green
            && !i.hrvDown10 && !i.rhrUp3 && (ignoringTemp || !i.tempUp03) && !i.rrUp10 && !i.sleepEffLow
            && i.pain <= ReadinessTuning.pushMaxPain && !i.sick && i.loadMod >= ReadinessTuning.pushMinLoadMod
    }

    private static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Sick flagged on any of d-N … d (inclusive of d), N = tempSickCorroborationDays.
    static func sickWithin(_ dateISO: String, sickDates: Set<String>) -> Bool {
        guard let d = isoFormatter.date(from: dateISO) else { return false }
        for k in 0...ReadinessTuning.tempSickCorroborationDays {
            if let day = Calendar(identifier: .gregorian).date(byAdding: .day, value: -k, to: d),
               sickDates.contains(isoFormatter.string(from: day)) { return true }
        }
        return false
    }

    // MARK: Rows, replay, formatting

    private static func variant(_ inp: Inputs, rec: DailyVerdictRecord, scores sc: SignalScores,
                                tempDelta: Double?, zero: Bool, floorAtYellow: Bool) -> Variant {
        let hasTemp = sc.temp != 0 || inp.tempUp03
        let zeroed = zero && hasTemp
        let j = zeroed ? zeroingTemp(inp, tempScore: sc.temp, convergenceBonus: sc.convergenceBonus) : inp
        var v = verdict(j)
        if floorAtYellow && v == .green { v = .yellow }
        let atMagnitude = (tempDelta ?? -Double.infinity) >= ReadinessTuning.tempWatchMagnitudeC
        let never = pushAllowed(j, verdict: v, ignoringTemp: zeroed)
        let blocksAtMag = never && !(zeroed && atMagnitude)
        return Variant(recovery: j.recovery, verdict: v, tempZeroed: zeroed, changed: v != rec.rawTruth,
                       pushIfWatchNeverBlocks: never, pushIfWatchBlocksAtMagnitude: blocksAtMag)
    }

    static func rows(from days: [Day]) -> [Row] {
        let sickDates = Set(days.compactMap { $0.logged?.sick == true ? $0.dateISO : nil })
        var streak = 0
        var out: [Row] = []
        for d in days {
            let rec = d.replayed
            if let t = d.tempDelta, t >= ReadinessTuning.tempWatchMagnitudeC { streak += 1 } else { streak = 0 }

            let inp = inputs(from: rec)
            let selfCheckOK = inp.map { verdict($0) == rec.rawTruth } ?? false
            let sc = rec.signalScores
            let within = sickWithin(d.dateISO, sickDates: sickDates)

            var a: Variant?, b: Variant?, c: Variant?
            if selfCheckOK, let inp, let sc {
                let corroborated = (( d.tempDelta ?? -Double.infinity) >= ReadinessTuning.tempWatchMagnitudeC
                                    && streak >= ReadinessTuning.tempSustainDays) || inp.rhrUp3 || inp.rrUp10
                a = variant(inp, rec: rec, scores: sc, tempDelta: d.tempDelta, zero: !corroborated, floorAtYellow: false)
                b = variant(inp, rec: rec, scores: sc, tempDelta: d.tempDelta, zero: !(corroborated || within), floorAtYellow: false)
                c = variant(inp, rec: rec, scores: sc, tempDelta: d.tempDelta, zero: !(corroborated || within), floorAtYellow: within)
            }

            var mismatch: Bool?
            if let lr = d.logged?.rawRecovery, let rr = rec.rawRecovery { mismatch = (lr != rr) }

            out.append(Row(
                dateISO: d.dateISO, baselineDays: d.baselineDays, lowBaseline: d.baselineDays < 14,
                tempDelta: d.tempDelta, rhrDelta: d.rhrDelta, rrDelta: d.rrDelta,
                tempScore: sc?.temp ?? 0, tempScoreFromDelta: tempScore(fromDelta: d.tempDelta),
                tempUp03: rec.tempUp03, rhrUp3: rec.rhrUp4, rrUp10: rec.rrUp10, tempStreak: streak,
                sick: d.logged?.sick ?? false, sickWithin: within,
                loggedTruth: d.logged?.rawTruth, loggedRecovery: d.logged?.rawRecovery,
                replayedRecovery: rec.rawRecovery ?? rec.rawTotal, replayedTruth: rec.rawTruth,
                recoveryMismatch: mismatch, selfCheckOK: selfCheckOK,
                pushActual: inp.map { pushAllowed($0, verdict: rec.rawTruth, ignoringTemp: false) } ?? false,
                a: a, b: b, c: c))
        }
        return out
    }

    /// Replays the engine on every history prefix. Manual inputs per day: pain 0 (not in the log) and
    /// isSick from that day's verdict-log flag (false when not logged). Nothing is persisted.
    static func replay(history: [DailyHealthPoint], log: [DailyVerdictRecord]) -> [Day] {
        var days: [Day] = []
        for i in history.indices {
            let prefix = Array(history[0...i])
            let dateISO = history[i].dayISO
            let logged = log.first { $0.dateISO == dateISO }
            let manual = ManualReadinessInputs(painLevel: 0, isSick: logged?.sick ?? false)
            let box = VerdictPersistence.Capture()
            let result = VerdictPersistence.$capture.withValue(box) {
                VerdictPersistence.withSuppressedPersistence {
                    ReadinessEngine.evaluate(history: prefix, manual: manual)
                }
            }
            guard let rec = box.record else { continue }
            let n = prefix.count
            days.append(Day(dateISO: dateISO,
                            baselineDays: n >= 2 ? min(ReadinessTuning.baselineMaxDays, n - 1) : n,
                            tempDelta: result.tempDelta, rhrDelta: result.rhrDelta, rrDelta: result.rrDelta,
                            replayed: rec, logged: logged))
        }
        return days
    }

    static func lines(_ rows: [Row]) -> [String] {
        func yn(_ b: Bool) -> String { b ? "Y" : "N" }
        func num(_ x: Double?) -> String { x.map { String(format: "%+.2f", $0) } ?? "n/a" }
        func cell(_ v: Variant?) -> String {
            v.map { "\($0.recovery)/\($0.verdict.rawValue)\($0.changed ? "*" : "")" } ?? "withheld"
        }
        func push(_ v: Variant?) -> String {
            guard let v, v.tempZeroed else { return "-" }
            return "\(yn(v.pushIfWatchNeverBlocks))/\(yn(v.pushIfWatchBlocksAtMagnitude))"
        }
        let ok = rows.filter(\.selfCheckOK).count
        var out: [String] = []
        out.append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        out.append("🔁 R1 REPLAY (DEBUG, read-only, nothing stored)")
        out.append("  assumptions: pain=0 on every replayed day (pain is not in the verdict log); isSick per day = that day's logged sick flag (false if not logged).")
        out.append("  counterfactuals zero the temp score and tempUp03, then recompute the convergence bonus, cluster count and force rules. Push uses the raw counterfactual verdict (no hysteresis hold).")
        out.append("  A = R1 as written (temp counts if delta>=\(ReadinessTuning.tempWatchMagnitudeC) and streak>=\(ReadinessTuning.tempSustainDays), or rhrUp3, or rrUp10). B = A + sick flagged on any of d-\(ReadinessTuning.tempSickCorroborationDays)…d. C = B + verdict floored at yellow in that window. '*' = verdict differs from replay. push cells = watch-never-blocks/watch-blocks-at-delta>=\(ReadinessTuning.tempWatchMagnitudeC).")
        out.append("  self-check: \(ok)/\(rows.count) rows match")
        for r in rows {
            if !r.selfCheckOK {
                out.append("  \(r.dateISO) | SELF-CHECK-FAIL replay=\(r.replayedTruth.rawValue) | counterfactuals withheld")
                continue
            }
            let base = "base=\(r.baselineDays)\(r.lowBaseline ? " LOW-BASELINE" : "")"
            let deltas = "Δtemp=\(num(r.tempDelta)) Δrhr=\(num(r.rhrDelta)) Δrr=\(num(r.rrDelta))"
            let derived = r.tempScore == r.tempScoreFromDelta ? "" : "(derived \(r.tempScoreFromDelta) !)"
            let flags = "tempUp03=\(yn(r.tempUp03)) rhrUp3=\(yn(r.rhrUp3)) rrUp10=\(yn(r.rrUp10)) streak=\(r.tempStreak)"
            let sick = "sick=\(yn(r.sick)) sick3d=\(yn(r.sickWithin))"
            let logged = "logged=\(r.loggedTruth?.rawValue ?? "n/a")/\(r.loggedRecovery.map(String.init) ?? "n/a")"
            let replay = "replay=\(r.replayedTruth.rawValue)/\(r.replayedRecovery)"
            let mm = r.recoveryMismatch == true ? " MISMATCH" : (r.recoveryMismatch == nil ? " (mismatch n/a)" : "")
            out.append("  \(r.dateISO) | \(base) | \(deltas) | tempScore=\(r.tempScore)\(derived) | \(flags) | \(sick) | \(logged) \(replay)\(mm) | A=\(cell(r.a)) B=\(cell(r.b)) C=\(cell(r.c)) | push now=\(yn(r.pushActual)) A=\(push(r.a)) B=\(push(r.b)) C=\(push(r.c))")
        }
        let cf = rows.filter { $0.a != nil }
        func changed(_ k: KeyPath<Row, Variant?>) -> Int { cf.filter { $0[keyPath: k]?.changed == true }.count }
        func gained(_ k: KeyPath<Row, Variant?>) -> String {
            let n = cf.filter { !$0.pushActual && $0[keyPath: k]?.pushIfWatchNeverBlocks == true }.count
            let m = cf.filter { !$0.pushActual && $0[keyPath: k]?.pushIfWatchBlocksAtMagnitude == true }.count
            return "\(n)/\(m)"
        }
        out.append("  days changed: A=\(changed(\.a)) B=\(changed(\.b)) C=\(changed(\.c)) (of \(cf.count) rows with counterfactuals)")
        out.append("  push days gained (never-blocks/blocks-at-magnitude): A=\(gained(\.a)) B=\(gained(\.b)) C=\(gained(\.c))")
        out.append("━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━")
        return out
    }
}

extension SharedStore {
    static func dumpR1Replay() {
        let days = R1Replay.replay(history: loadHistory(), log: loadVerdictLog())
        for l in R1Replay.lines(R1Replay.rows(from: days)) { print(l) }
    }
}
#endif
