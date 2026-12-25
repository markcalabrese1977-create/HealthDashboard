# HealthDashboard — Build Plan

Live plan only. History: HealthDashboard-Build-Plan-Archive.md. Git facts: run scripts/plan-status.sh. Rules: CLAUDE.md.

## Now

- **F-54 — morning-only verdict (owner decision 2026-12-20).** The load term leaves the verdict (rawTruth, action, push, preR1RawTruth); loadMod is still logged beside the old rule's total and verdict, and the card says today's activity in words. Exit: reviewed, merged and installed; the F-54 review gate below then decides keep or revert.
- **Collect mornings (alongside):** ratings, verdicts and old-rule values, until the R1 live review. Exit: the R1 live review (gate below) runs on the collected days.
  - Done: F-59 settled morning verdict (last record written before 11:00, stored once at the first write at or after it); the match label uses it, the card line names a change since rating.
  - Done: F-60 floor copy on the card (yellowIllnessFloor state for a floored green-score day).
  - Done: F-55 to F-58 cleanup (load card states deleted, old workout names shown by current name, pin tests for the F-54 and reveal survivors).
  - Done: F-62 efficiency keeps nights whose gap is recorded awake time; F-63 dot per night on detail charts with a missing night; F-64 efficiency context sentence; F-18 no hold for a gap in the history, own label on first run.

## Next

Ordered.

1. **R2 — score-path gate.** Gate: R2 start. Spec below.
2. **R0b — make evaluate() pure.**
3. **R4 — HRV smallest worthwhile change.** Gate: R4 start. Spec below.
4. **L4 — Apple Health Age:** show Apple's number only if HealthKit exposes it; never build against private symbols. Gate: L4.
5. **L2 — Strength** (EP e1RM projection, same pattern as mechanicalLoad). Scope not specified.
6. **L3 — DXA body composition** (surface the existing DXA code as a marker). Scope not specified.
7. **S1 — self-rating gate (parallel, owner decision).** Morning "how ready do you feel" rating before the verdict is shown, plus a session rating; display and storage only. Gate: Self-report review.
8. **S2 — session effort from Apple Effort + EP load (parallel, owner decision).** Built on s2-session-effort; display and storage only. Exit: on device, the 2026-12-05 Traditional Strength Training workout (2:16-3:09 PM) shows effort 6, source user, in the self-report dump.

Track L rule: independent markers, no fusion score; do not replicate Apple's Longevity tab.

Parked:

- **L1 — VO2max calibration.** Parked 2026-12-19. Capture slice is code-complete on feature/vo2max-capture and test/vo2max-on-main (both pushed), unverified on device. Revive when: the owner wants calibrated VO2max, or Apple exposes Health Age and a comparison is worth having. On revival: rebase onto main, then one strap-paired capture with stored HR checked against the Watch.

## Gates

| Gate | Blocks | Exit criterion | Review by |
|---|---|---|---|
| R1 live review | R2 | compare preR1RawTruth with live verdicts against owner labels. preR1 applies the illness floor from 2026-12-23 (preR1Floored); 12/23 logged preR1=green before the fix and reads as yellow | 2026-12-27 |
| R2 start | R2 | R1 exit gate met | 2026-12-27 |
| R2 start prerequisite | R2 | a deliberate engine-level fixture at each score cutoff; mutation table (full suite) clean | 2026-12-27 |
| R4 start | R4 | R2 exit gate met | 2027-01-15 |
| L4 | L4 | iOS 27.3 SDK installed | 2027-01-15 |
| S3 live review | — | compare signalScores.sleepEff (old rule) with verdicts and morning ratings; review illnessFloor days against owner labels | 2027-01-17 |
| F-54 review | — | compare oldRuleTruth with live verdicts and captured-reveal ratings; keep or revert | 2027-01-17 |
| Shadow verdict | — | Decisions entry: adopt or remove | 2027-01-15 |
| Self-report review | — | 30 rated mornings; decide whether the rating becomes a corroborator. Only rows with captured reveal-time values count, from the day reveal-time capture ships. Captured before F-59, settled by hand from the write history: 12/20 ready/green, 12/21 ready/green (sick flag at 19:31, after the cutoff), 12/22 takeItEasy/red, 12/23 holdBack/yellow. | 2027-01-17 |

## Follow-ups

- F-01 [R0] Exposing rhrBase/hrvBase/sleepTarget/tempBase/rrBase/trimpBase (+spo2Base) on ReadinessResult is done by R0 (commit 2).
- F-02 [R0b] Delete the `baseline = cur − delta` derivation in MetricPresentation (BaselineIdentityTests pins it until then) and give Training Load its engine baseline.
- F-03 [unassigned] Load baselines disagree (#13): tiles use a MEAN of prior days > 0, loadMod a MEDIAN TRIMP baseline, detail views a third rule.
- F-04 [unassigned] Workout avgHR is the unweighted mean of HR samples (dense stretches dominate); changing it means bumping WorkoutHRCache.version.
- F-05 [R1] wristTempDeltaC stores absolute °C; fix the comment only, never rename (Codable key).
- F-06 [unassigned] Efficiency 0.08 h gap guard rejects clean Watch nights; should it be source-gated?
- F-07 [unassigned] driverReason "Above your target" (#12) fires at median + 0.5, not above target; moot: S3 removed the promotion and this reason.
- F-08 [unassigned] Medium widget "Yellow · Held" pill fit is Inferred, not seen on device.
- F-09 [unassigned] Watch payload not refreshed on a manual sick/pain edit (low).
- F-10 [unassigned] Training Load: a workout with no HR samples renders as a rest day (low).
- F-11 [unassigned] Refresh note shows last user-tap time and can disagree with "As of".
- F-12 [unassigned] Lean mass: tile uses last − first, detail view a regression slope (#17).
- F-13 [unassigned] Lean Mass (7d Δ) shows "+0.0 lb" instead of "--" with one reading.
- F-14 [unassigned] Body "/week" rate regresses on reading ordinal, not calendar day.
- F-15 [unassigned] Waist "4w Δ" baseline has no upper age bound.
- F-16 [unassigned] Weight polarity is hard-coded "lower is better"; owner to confirm direction.
- F-17 [unassigned] persistManual stamps snapshot.updatedAt with no fetch (Inferred, not run).
- F-19 [unassigned] Weekly card: replace the .empty equality check in WeeklyVerdictInput.todayTruth.
- F-20 [unassigned] A refresh after midnight on thin overnight data counts as a current verdict.
- F-21 [unassigned] Watch complication has no verdict day or staleness state.
- F-22 [unassigned] Small widget labels and values truncate (fixed 78 pt sparkline).
- F-23 [unassigned] Treadmill duplicate-workout guard: decide if needed (default: no).
- F-24 [unassigned] Stashes (two HD, one EP) are patch-exported: apply or drop.
- F-25 [unassigned] Delete merged branches (HD origin/readiness-gate-hold-messaging; EP fix/planmemory-inprogress, origin/feat/coach-first-mvp).
- F-26 [unassigned] EP feat/in-app-guide to main, after the known-failures check.
- F-27 [R1] A DEBUG replay (`SharedStore.dumpR1Replay()`, once per launch) prints, per stored day, what R1 variants A (as written), B (+ sick within 3 days) and C (B + yellow floor) would have changed; read it before deciding the open R1 questions.
- F-29 [unassigned] 14-day feel-vs-dashboard strip (self-report vs displayed verdict per day).
- F-30 [unassigned] Disagreement scoreboard: counts with n, outcome bias labelled (a rating made before the verdict is not independent of how the day went).
- F-31 [unassigned] Rate the morning question from the Watch.
- F-32 [unassigned] The self-report store (health.selfReport.v1) has no backup and no export.
- F-46 [unassigned] Remove the dead "Sleep Efficiency" driver copy in ReadinessPresentation.swift (driverDisplays, plus the tests that feed it synthetic drivers): the engine no longer produces that driver (S3 B).
- F-33 [unassigned] Trends card hides body-trend rows while the self-rating gate is up.
- F-47 [unassigned] Review the hysteresis hold against morning ratings once 30 are collected.
- F-48 [unassigned] SpO2 dipped 1.1 on 12/03, the day before a sick flag; watch for repeats.
- F-49 [unassigned] SpO2 tile is labelled 'Sleep avg' but the value is a noon-to-noon mean including daytime readings; fix the label or the window, and show the delta vs baseline like the other tiles.
- F-50 [unassigned] HRV (Sleep) duplicates the HRV tile and RHR (Apple) is reference-only: consider removing both.
- F-51 [unassigned] Card copy: 'Recovery signals are aligned' and 'Some signals are mixed' appear in the same explanation when HRV is the only negative.
- F-52 [R4] HRV driver reads 'within normal range' while scoring -1 (12/09: -8.4%).
- F-53 [R4] 12/10: HRV +30.6% scored +2 on a morning the owner rated hold back; review the positive HRV bands.
- F-61 [unassigned] Settle edge cases: a day with no verdict write at or after 11:00, and a pre-cutoff record computed from history that still ends yesterday. Decide and test.
- F-65 [unassigned] Watch decode failures are silent (try? at WatchSessionReceiver.swift:31, :50 and WatchComplication.swift:14), so an older Watch build shows stale data with no sign when the phone sends a value it doesn't know. Log the failure and surface a stale marker. Also confirm whether devicectl install updates the Watch app. Every target reports version 1.0 (1), so installed builds can't be told apart. Stamp the short commit hash into the phone and Watch apps at build time and show it on a debug line (phone dump, Watch root view), so an install can be confirmed on each device. 2026-12-24: Watch showed 'Updated 2:29' after the 2:11 phone install, so decoding works on the current pairing.
- F-66 [unassigned] Today's context card on the metric detail screen is narrower than its neighbours.
- F-67 [S3 live review, 2027-01-17] A floor-only yellow (illnessFloor true: verdict before the floor green) triggers the next-day hysteresis hold, because the floor also sets rawRecoveryTruth. 12/25 was held yellow after 12/24's floor-only yellow. Built 2026-12-25: no hold when yesterday's illnessFloor is true, in the engine gate and in DisplayedTruth.resolve, mirroring the load-only exemption (unreachable since F-54). Built 2026-12-25. At the S3 live review, check the next illness for the day after the floor ends. 12/24 rrUp10 explained: two-day RR average 20.22 (12/23 = 22.17) vs base 19.02.
- F-42 [unassigned] Big temp spikes cluster on partial-mask nights (10 of 13); myAir data is not available to the app, so no automatic input.
- F-43 [unassigned] Watch sleep exceeds mask-on time by 2+ h on 40% of nights. Owner confirmed 2026-12-07: this is real unmasked sleep, mostly weekends. No app input planned; R1 covers the wrist-temp side effect.
- F-44 [unassigned] SpO2 daily value mixes daytime and overnight readings; consider sleep-window only.
- F-45 [unassigned] SpO2 drop may corroborate temp (13 low-SpO2 nights showed RHR +1.7, HRV -5%); review after 60 days of ingested data.

## Decisions

- 2026-12-25 F-67 built at owner's direction on f67-floor-no-hold (red cccaf79): a raw green day is not held when yesterday's record has illnessFloor true, in the engine gate and in DisplayedTruth.resolve; illnessFloor false or nil holds as before. No golden changed. The settled and reveal-time verdicts are write-once, so 12/25's stored values stay yellow; only values recomputed from the log (weekly card, self-report latest) read green. Not merged, pushed or installed.
- 2026-12-24 merged to main: F-55/F-58 test gaps, F-56 dead load states removed, F-57 activity names, F-62 efficiency gap rule, F-63/F-64 efficiency screen, F-18 hold on a missing day. Efficiency screen device-verified 12/24.
- 2026-12-24 F-18 decided by owner: a raw green day whose yesterday has no record is not held when the log has an earlier record (engine gate and DisplayedTruth.resolve change together; the weekly card carries whether an older record exists when the day before the week is missing). A first run (no record before today) keeps the hold, labelled "Confirming: first day of data" (DivergenceReason.firstRunHold, from ReadinessResult.firstRunHold); "Held from yesterday" appears only when yesterday's record caused the hold. No golden changed. Red tests d742fe1.
- 2026-12-24 F-62: efficiency rejects a night only when (inBed − asleep) − awake/60 exceeds effMaxGapHours; nil awake is the old rule. Owner kept this rule over a test that expected a 2.5 h gap with 40 awake minutes to stay nil (it leaves 1.83 h and is kept); a 3.0 h gap with 40 awake minutes stays nil. Applies to effCur, effBase, sleepEffLow, the old-rule log score, the detail chart and EfficiencySeries. F-63 point dots and F-64 wording built with it.
- 2026-12-24 F-55 to F-58 done at owner's direction, no behaviour change to the verdict. F-56: yellowLoad, yellowLoadMinorDrivers, redLoad and greenNoPushLoad, their four copy enums, the load-origin calm driver rows and ReadinessResult.canPushKeyLiftWithoutLoad deleted; nothing persisted decodes into a message state (it is computed on each render from a fresh result), and old JSON carrying the field still decodes. A yellow with no negative driver now routes to yellowIsolated. CanPushWithoutLoadTests renamed CanPushKeyLiftTests. F-57: fixed at display, not in storage: WorkoutEffortDump maps a stored "Activity N" through HealthKitManager.activityName; cached entries are unchanged. F-58 and F-55: pin tests in FollowUpPinTests, aim shown by mutating ReadinessEngine.swift:484, R1Replay.swift:122 and SelfReport.swift:194. No golden changed. Red tests 73bc8a3, c6c2f0f.
- 2026-12-23 stack merged to main: reveal capture, F-54 morning-only verdict, F-59 settled verdict, F-60 floor card. Device-verified 12/20–12/23.
- 2026-12-23 F-59, F-60 and the preR1 floor built at owner's direction. Settled morning verdict: the day's last verdict record written before SelfReportSettleRule.cutoffHour (11), stored write-once on DailySelfReport by the first stored verdict-log write at or after it (VerdictLogWriteHook, installed by the app, not under XCTest); no record before the cutoff stores settledAt alone (label "no settle"). The dump label uses settled ("pending" before it); captureReveal timing unchanged. preR1RawTruth applies the illness floor, marked by DailyVerdictRecord.preR1Floored. Card: yellowIllnessFloor state ahead of the driver-count branch. No golden changed. Red tests b0f7d5e.
- 2026-12-23 R1 start gate closed: its exit criterion (R0 device-checked on the install branch) was met 2026-12-07 (entry below); the row had outlived its Review-by date.
- 2026-12-20 F-54: owner chose the morning-only verdict. The load term is out of rawTruth (now the recovery-only verdict), action, canPushKeyLift and preR1RawTruth; total = recoveryScore (rawTotal, totalScore). loadMod is still computed and logged, with oldRuleTotal / oldRuleTruth and signalScores.loadScored = false; ReadinessResult and the write history carry loadMod. pushMinLoadMod deleted. The hold gate's load-origin branch, DisplayedTruth and ShadowVerdict are unchanged. Card: one activity line, no widget or Watch line. Goldens changed: yellow_load_only and red_load_recovery_green only (hand-edited to the engine output); guard pin bcffedce. Red tests 2a97917.
- 2026-12-20 R2 start prerequisite amended: "and for the load term" removed, since load no longer enters the score.
- 2026-12-19 Self-report compares the rating with the verdict captured at reveal (write-once on the day's self-report), not the latest log record: the log keeps only the last write per day, and 12/12, 12/13 and 12/14 were rewritten from green to yellow after the rating. Card line reads the captured values; the verdict card still shows the current verdict.
- 2026-12-19 L1 parked at owner's direction; branches kept, worktree removed.
- 2026-12-10 workout-hr-cache device check passed 2026-12-10: TRIMP identical on 12/09, overnight background runs 0.3-2.7 s, max of last 50 refreshes 4.2 s, no expiries.
- 2026-12-10 Stack merged to main in one step: every change ran on device between 12/06 and 12/10. Gates "Stack to main" and "evaluate() purity" closed by this merge (their exits are met).
- 2026-12-10 Merged branches and their worktrees removed after the stack merge.
- 2026-12-10 12/10 owner note: cold still lingering six days after the 12/04 sick flag; verdict green +2. Second green morning while unwell (also 12/05). Input for the 1/17 decision on whether the morning rating should cap the verdict.
- 2026-12-10 First "dashboard softer" disagreement 12/10: owner rated hold back, verdict green +2 on a 30.6% HRV rise.
- 2026-12-09 S3 device check passed 2026-12-09: SpO2 28 of 28 days produced a value, 2 of 28 score below 0 (12/03, 12/08), verdict log decodes, verdict unchanged.
- 2026-12-09 R3 merge gate closed: device check passed 12/09.
- 2026-12-09 R3 device check passed 2026-12-09: SleepTarget 7.50, sleep 7.57 h scored 0, verdict log decodes, rating "ready" matched a green verdict.
- 2026-12-09 Two background runs expired 12/08 (27.8 s and 21.2 s); workout-hr-cache merge is next after S3.
- 2026-12-08 R1 device check passed 2026-12-08: the corroborated case was seen 12/07; on 12/08 wrist temp returned to baseline, raw green, preR1 green.
- 2026-12-08 First rating/verdict disagreement 12/08: owner rated ready, raw verdict green, display held at yellow by the one-day hold.
- 2026-12-07 +1 long-sleep promotion removed: over 8.5 h is a weekend habit (70% Fri/Sat) with HRV +1.2%. Sleep duration now scores 0 or negative only; the short bands are unchanged. No parity golden changed.
- 2026-12-07 SpO2 was nil because zero-duration samples got zero weight; fixed with a plain daily mean. Source is iPhone. DIAG on device: 516 samples, all 0.0 s, 14-24 per day, 28 days with samples, 0 produced a value. Scoring bands unchanged; noon-to-noon bucketing kept (F-44).
- 2026-12-07 Illness carryover floor added with S3-B: retiring the efficiency score would have turned 2026-12-06 green, a day the owner labelled yellow. A sick record on any of the previous 3 days (today not sick) floors the raw verdict at green to yellow only, through the shared verdictFor (rawTruth and rawRecoveryTruth agree; preR1RawTruth is not floored). Logged as illnessFloor; the card adds one sentence. Closes F-28.
- 2026-12-07 Sleep-efficiency score retired, measurement kept: no relation to HRV, resting HR or wrist temp over 325 nights, consistent with the 8/26 composite result. sleepEff no longer enters recoveryScore, confidence, clusterCount, convergence or push permission; the "Sleep Efficiency" driver and "Sleep quality ↓" flag are gone and the tile is neutral. signalScores.sleepEff logs the old-rule score with effScored = false; sleepEffLow stays a logged raw flag. Golden changed: green_missing_signals only.
- 2026-12-07 AHI and mask leak will not be integrated: no relation to any scored signal.
- 2026-12-07 Session side of the self-report comes from Apple Effort plus EP mechanical load; manual session rating removed at owner's direction.
- 2026-12-07 R0 device check passed 2026-12-07: two consecutive log days with signalScores, sums verified.
- 2026-12-07 R3 integrated on r3-integration; install held until after the 2026-12-08 R1 morning reading.
- 2026-12-07 R1 start gate amended to "R0 device-checked on the install branch". R1 is built ahead of R3 on owner instruction.
- 2026-12-07 Owner labels: 11/10 and 11/23 should have been yellow; 11/16 green; 11/30 red was wrong; yellow was probably right; 12/05 should have been yellow; 12/06 yellow was right. R1 uses the recent-sick corroborator.
- 2026-12-07 R1 rule: temp is corroborated by rhrUp3, rrUp10, 0.7 °C or more on three calendar-consecutive days with readings, or sick today or in the verdict log on any of the previous three days. Uncorroborated temp scores 0 at any size and does not count toward clusters, the convergence bonus or the sick force-red clause. The watch flag shows only when raw tempUp03 fired; the message sentence and the push block apply only at 0.7 °C or more. tempUp03 stays the raw flag in the log; tempCorroborated and preR1RawTruth are added.
- 2026-12-06 Self-rating is collected before the verdict is shown and has no scoring effect: the engine, ReadinessTuning and DailyVerdictRecord never read it; only the display of today's verdict and values is withheld until it is answered or skipped.
- 2026-12-06 R0 built and merged into device-test: named constants (cf84943), baselines on ReadinessResult (1ab384d), per-signal scores on DailyVerdictRecord (a9f2cde). Parity golden byte-identical; MetricBands engine-line comment refreshed. Device check pending.
- 2026-12-06 CLAUDE.md carries the methodology invariants as live rules; the plan no longer restates them.
- 2026-12-06 Engine modification hold retired; no longer observed. Per-item exit gates and parity goldens govern.
- 2026-12-06 Narrow background fetch was built 12/04; supersedes the 12/02 conditional decision.
- 2026-12-06 EP backup covers SessionHistory including mechanicalLoad; open item closed.
- 2026-12-06 R4 HRV series = mean of raw SDNN samples in verified sleep windows, falling back to Apple's daily SDNN; R4's "resolve the series" prerequisite is met.
- 2026-12-06 Plan split into live plan + Archive; git facts come from scripts/plan-status.sh, not hand-written.
- 2026-11-17 R3: +1 promotion uses the constant (sleepNeedHours + 1.0), not sleepBase. Red tests 50ffbdc, constants + engine ae06b7a, goldens + guard 0422685; suite 293/293.
- 2026-11-17 Merged to main: readiness-display-context (aa113ee), fix/refresh-watchdog (bc27e47).
- 2026-11-17 diagnostic/verdict-write-trace-rebased parked (persistManual stale-write fixed in 3701b53); delete after 30 days if unused.
- 2026-11-16 HD will not replicate Apple's Longevity tab or Health Age.
- 2026-11-16 L1 work and merge from test/vo2max-on-main, which supersedes feature/vo2max-capture.
- 2026-08-26 Composite driver swap retired; the sleep composite is display-only.

## Specs

Verbatim from the previous plan (R1 also carries the pin-test line from r3-fixed-sleep-need).

**R1 — Temp corroboration (FIRST)**
- Prerequisite: per-signal scores on `DailyVerdictRecord` (see Cross-cutting) land first, so R1's effect is measured, not inferred.
- Named constants: `tempWatchMagnitudeC = 0.7`, `tempSustainDays = 3`.
- Temp score and `tempUp03` count toward `recoveryScore` / `clusterCount` only if (|Δ| ≥ `tempWatchMagnitudeC` AND streak ≥ `tempSustainDays`) OR `rhrUp3` OR `rrUp10`. Otherwise emit a "Wrist Temp ↑ (watch)" flag only, score 0.
- Streak is computed from `history`, not the verdict log (the log is capped at 30 days and is written as a side effect of `evaluate()`).
- Keep the rolling 28-day median baseline (environment and season shift it).
- Decision required: does the watch flag still block `canPushKeyLift` (line 515)? Default: no.
- Later phase: `NightContextTag.warmRoom` downgrades temp to watch-only.
- Open question: "Day 3 of temp on 11/17 with heat on all three nights — consider bringing the warmRoom downgrade into R1 rather than a later phase."
- Also fix: `wristTempDeltaC` holds absolute °C (`HealthKitManager.swift:472`). Rename it or correct the comment at `SharedHealthSnapshot.swift:91` (and the lines above it, which describe it as a deviation near 0).
- Red tests — pin test (passes on current engine, guards the refactor): wrist temp −0.5 °C → tempScore 0, tempUp03 false, no Wrist Temp driver. Scoring is elevation-only today (ReadinessEngine ~208–216); R1 must not change that.
- Exit gate: 11/16-style inputs (temp +1.3, RHR/RR near baseline) produce no temp score and a watch flag; temp with RHR or RR corroboration, or sustained ≥ 3 days at ≥ 0.7, still scores.

**R2 — Score-path gate**
- A signal's score contributes to `recoveryScore` only if its own cluster flag is true; otherwise it contributes 0 and is surfaced as a minor driver.
- Remove `forceYellow` (`clusterCount ≥ 2`, line 388) if line 407 subsumes it.
- Expected 11/16 outcome with R1 + R2: green + temp watch.
- Validate with query D (`SharedStore.dumpSubThresholdYellows()`) before and after over the 30-day log: `scoreOnly` and `zeroFlag` should fall to ~0.
- Exit gate: no yellow reachable from signals that each sit below their own flag threshold; parity goldens regenerated and reviewed line by line.

**R4 — HRV smallest worthwhile change (LAST)**
- Prerequisite: resolve what the HRV series is. HealthKit HRV is SDNN (sparse spot readings), not rMSSD — confirm what `hrvMS` ingests, and document what the "HRV (Sleep) — verified sleep window" tile computes.
- Then: `hrvSWCMultiplier = 0.5`; score only when |Δ ln(HRV)| > `hrvSWCMultiplier` × rolling SD of ln(HRV) over the baseline slice, with a named minimum-sample-count constant below which the legacy % bands apply.
- Delete the dead −2/−3 branches (line 144 clamps all negatives to −1).
- Exit gate: HRV series identity documented; SWC threshold reproduces the intended 11/16 outcome (−6.8% on a ~23.6 ms baseline does not score unless it clears 0.5 × SD).

### L1 — VO2max calibration (parked 2026-12-19)

Purpose: validate the input that feeds Apple's Health Age. Branches: `feature/vo2max-capture` (`a3812c4`) and `test/vo2max-on-main` (`bdcf44a`, `a3812c4` plus merges of `main`); both pushed 2026-11-16, unmerged. `test/vo2max-on-main` supersedes `feature/vo2max-capture` (same capture commit plus merges of `main`); work and merge from it. Sequence:

1. Push (done 2026-11-16).
2. One real strap-paired capture with stored HR verified against what the Watch showed.
3. Edit-window fix: re-check on device; `test/vo2max-on-main` may already seed correctly (`CardioCalibrationLogView.swift:357–358` seeds the pickers from `p.date` and `durationSeconds`). Unresolved: `:309` reseeds provenance from `orig.hrResolvedInterval`, and `:305` derives the stored duration from the resolved interval, so the end time may still be resolved-window-anchored.
4. 6–10 points in a rolling 90-day window, intensity spread across 60–85% of max HR.
5. Trend tile showing calibrated VO2max beside Apple's VO2 max estimate.

Exit gate: step 2 verified; the stored points (key `cardioCalibrationPoints`, `CardioCalibrationStore.swift:16`) inspected — no debug dump exists on the branch, so one is needed or the points must be read in-app.

**Original Phase 7 text (preserved):**

#### Phase 7 — VO2max estimator (parallel track — capture slice complete)

VO2max = the bridge keystone between readiness and longevity. Capture-first slice is code-complete (`feature/vo2max-capture`): `CardioCalibrationPoint` model, ACSM metabolic conversion, App Group persistence via `CardioCalibrationStore`, SwiftUI logging screen with workout-anchored HR resolution, delete/edit CRUD, optional provenance fields (`hrSampleCount`, `hrSourceName`, `hrResolvedInterval`, `workoutUUID`). Nothing wired to dashboard or verdict yet by design.

Capture protocol: steady-state segments 5–8 min at 60–85% max HR (≈102–145 bpm), 6–10 points in a rolling 90-day window, intensity spread across the submaximal range weighted over raw point count; each recorded as a strap-paired Apple Workout so HR lands in HealthKit.

Exit gate before push/PR: one real strap-paired capture with stored HR verified against the Watch. Queued: edit-window display-anchor fix.
- F-34 [after R1] Adopt red confirmation (the shadow verdict) as the item after R1.
- F-35 [unassigned] Daily label capture, no scoring effect: morning self-rating recorded BEFORE the verdict is shown, plus a post-session rating. Purpose: score dashboard-vs-body disagreements against what happened next.
- F-36 [unassigned] R1Replay mismatch marker should compare verdict and flags, not recovery only.
- F-37 [R0b] evaluate() now reads the verdict log (recent-sick corroborator for temp); make it an input when evaluate() becomes pure.
- F-38 [unassigned] R1Replay variants A/B/C are no-ops now that the engine applies the rule; retire them and keep the mirror.
- F-39 [unassigned] Debug dumps only print after a foreground refresh; a launch on fresh data prints none. Print them once per launch.
- F-40 [R2] Boundary fixtures for mutation survivors 7, 9, 11.
- F-41 [unassigned] Derive a session-quality measure from effort and load once several weeks are collected.
