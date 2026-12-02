import XCTest
@testable import HealthDashboard

// Shadow verdict: downgrades an unconfirmed one-night red to yellow, logged beside the live verdict.
// Nothing here changes what ReadinessEngine returns; the shadow log is write-only observability.

final class ShadowVerdictRuleTests: XCTestCase {

    private func resolve(
        raw: ReadinessStatus,
        recovery: ReadinessStatus? = nil,
        score: Int? = -5,
        sick: Bool = false,
        pain: Int? = nil,
        prior: ReadinessStatus? = nil
    ) -> ShadowVerdict.Result {
        ShadowVerdict.resolve(rawTruth: raw, rawRecoveryTruth: recovery, rawRecovery: score,
                              isSick: sick, painLevel: pain, priorDayRecoveryTruth: prior)
    }

    // 1. Not red: shadow equals the live verdict, no confirmation.
    func testNonRedDaysShadowEqualsLive() {
        for s in [ReadinessStatus.green, .yellow] {
            let r = resolve(raw: s, recovery: .red, sick: true, prior: .red)   // even with red-ish inputs
            XCTAssertEqual(r.verdict, s)
            XCTAssertNil(r.confirmation)
        }
    }

    // 2. Red from load alone (recovery verdict present and not red).
    func testLoadDrivenRed() {
        let r = resolve(raw: .red, recovery: .yellow, prior: .red)
        XCTAssertEqual(r.verdict, .red)
        XCTAssertEqual(r.confirmation, .loadDriven)
        XCTAssertEqual(resolve(raw: .red, recovery: .green).confirmation, .loadDriven)
    }

    func testNilRecoveryTruthSkipsTheLoadDrivenCheck() {
        let r = resolve(raw: .red, recovery: nil)
        XCTAssertEqual(r.verdict, .yellow)
        XCTAssertEqual(r.confirmation, .unconfirmed)
    }

    // 3. Symptoms.
    func testSickConfirmsRed() {
        let r = resolve(raw: .red, recovery: .red, sick: true)
        XCTAssertEqual(r.verdict, .red)
        XCTAssertEqual(r.confirmation, .symptomConfirmed)
    }

    func testPainAtThresholdConfirmsRedAndBelowDoesNot() {
        XCTAssertEqual(ShadowTuning.painSymptomThreshold, 5)
        XCTAssertEqual(resolve(raw: .red, recovery: .red, pain: 5).confirmation, .symptomConfirmed)
        XCTAssertEqual(resolve(raw: .red, recovery: .red, pain: 4).confirmation, .unconfirmed)
        XCTAssertEqual(resolve(raw: .red, recovery: .red, pain: nil).confirmation, .unconfirmed)
    }

    // 4. Second consecutive red night.
    func testSecondConsecutiveRedIsConfirmed() {
        let r = resolve(raw: .red, recovery: .red, prior: .red)
        XCTAssertEqual(r.verdict, .red)
        XCTAssertEqual(r.confirmation, .confirmedSecondNight)
    }

    func testCleanPriorDayDoesNotConfirm() {
        XCTAssertEqual(resolve(raw: .red, recovery: .red, prior: .yellow).confirmation, .unconfirmed)
        XCTAssertEqual(resolve(raw: .red, recovery: .red, prior: .green).confirmation, .unconfirmed)
    }

    // 5. Severity override.
    func testSevereRecoveryScoreOverrides() {
        XCTAssertEqual(ShadowTuning.redSeverityOverrideRecoveryScore, -10)
        let r = resolve(raw: .red, recovery: .red, score: -10)
        XCTAssertEqual(r.verdict, .red)
        XCTAssertEqual(r.confirmation, .severityOverride)
        XCTAssertEqual(resolve(raw: .red, recovery: .red, score: -11).confirmation, .severityOverride)
        XCTAssertEqual(resolve(raw: .red, recovery: .red, score: -9).confirmation, .unconfirmed)
        XCTAssertEqual(resolve(raw: .red, recovery: .red, score: nil).confirmation, .unconfirmed)
    }

    // 6. One-night red, clean prior day, no symptoms, not severe.
    func testUnconfirmedOneNightRedDowngradesToYellow() {
        let r = resolve(raw: .red, recovery: .red, score: -7, prior: .green)
        XCTAssertEqual(r.verdict, .yellow)
        XCTAssertEqual(r.confirmation, .unconfirmed)
    }

    // Order of the rules.
    func testRuleOrder() {
        XCTAssertEqual(resolve(raw: .red, recovery: .red, score: -12, sick: true, prior: .red).confirmation,
                       .symptomConfirmed, "symptoms before second night")
        XCTAssertEqual(resolve(raw: .red, recovery: .red, score: -12, prior: .red).confirmation,
                       .confirmedSecondNight, "second night before severity")
        XCTAssertEqual(resolve(raw: .red, recovery: .yellow, sick: true).confirmation,
                       .loadDriven, "load-driven before symptoms")
    }
}

final class ShadowVerdictLogTests: XCTestCase {

    private var suite: UserDefaults? { UserDefaults(suiteName: SharedStore.appGroupID) }
    private var savedVerdict: Data?
    private var savedShadow: Data?

    override func setUp() {
        super.setUp()
        savedVerdict = suite?.data(forKey: SharedStore.verdictLogKey)
        savedShadow = suite?.data(forKey: SharedStore.shadowVerdictLogKey)
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        suite?.removeObject(forKey: SharedStore.shadowVerdictLogKey)
    }

    override func tearDown() {
        if let savedVerdict { suite?.set(savedVerdict, forKey: SharedStore.verdictLogKey) }
        else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
        if let savedShadow { suite?.set(savedShadow, forKey: SharedStore.shadowVerdictLogKey) }
        else { suite?.removeObject(forKey: SharedStore.shadowVerdictLogKey) }
        super.tearDown()
    }

    private func iso(_ offset: Int) -> String {
        let cal = Calendar(identifier: .gregorian)
        let base = cal.date(from: DateComponents(year: 2001, month: 1, day: 1))!
        let d = cal.date(byAdding: .day, value: offset, to: base)!
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private func rec(_ day: Int, raw: ReadinessStatus, recovery: ReadinessStatus? = nil,
                     score: Int = -5, sick: Bool = false) -> DailyVerdictRecord {
        DailyVerdictRecord(dateISO: iso(day), rawTotal: score, rawRecovery: score, rawTruth: raw,
                           sick: sick, rawRecoveryTruth: recovery ?? raw)
    }

    private func seedVerdictLog(_ records: [DailyVerdictRecord]) {
        suite?.set(try! JSONEncoder().encode(records), forKey: SharedStore.verdictLogKey)
    }

    // Two consecutive reds -> day 2 shadow red, confirmedSecondNight; day 1 is the downgraded one.
    func testTwoConsecutiveRedsConfirmOnDayTwo() {
        SharedStore.appendVerdictLog(rec(0, raw: .red, score: -7))
        SharedStore.appendVerdictLog(rec(1, raw: .red, score: -7))

        let log = SharedStore.loadShadowVerdictLog()
        XCTAssertEqual(log.map(\.dateISO), [iso(0), iso(1)])
        XCTAssertEqual(log[0].shadowVerdict, .yellow)
        XCTAssertEqual(log[0].redConfirmation, .unconfirmed)
        XCTAssertEqual(log[1].shadowVerdict, .red)
        XCTAssertEqual(log[1].redConfirmation, .confirmedSecondNight)
        XCTAssertEqual(log[1].priorDayRecoveryTruth, .red)
    }

    // A missing day between two reds is a gap: the second is not confirmed.
    func testGapDayIsUnconfirmed() {
        SharedStore.appendVerdictLog(rec(0, raw: .red, score: -7))
        SharedStore.appendVerdictLog(rec(2, raw: .red, score: -7))   // day 1 never logged

        let day2 = SharedStore.loadShadowVerdictLog().first { $0.dateISO == iso(2) }
        XCTAssertNil(day2?.priorDayRecoveryTruth)
        XCTAssertEqual(day2?.shadowVerdict, .yellow)
        XCTAssertEqual(day2?.redConfirmation, .unconfirmed)
    }

    private var todayISO: String { LiveEvaluationPolicy.todayISO() }

    func testRecordCarriesTheLiveFieldsAndFlags() {
        let r = DailyVerdictRecord(dateISO: iso(0), rawTotal: -8, rawRecovery: -6, rawTruth: .red,
                                   rhrUp4: true, sleepShort1: true, sick: false, rawRecoveryTruth: .red)
        SharedStore.appendVerdictLog(r)
        let s = SharedStore.loadShadowVerdictLog().first
        XCTAssertEqual(s?.rawTruth, .red)
        XCTAssertEqual(s?.rawRecoveryTruth, .red)
        XCTAssertEqual(s?.rawTotal, -8)
        XCTAssertEqual(s?.rawRecovery, -6)
        XCTAssertEqual(s?.rhrUp3, true, "rhrUp4 is the legacy key for rhrUp3")
        XCTAssertEqual(s?.sleepShort1, true)
    }

    // Pain is today's Reality-check value: stamped only on today's own write.
    func testPainLevelIsRecordedOnlyForToday() {
        SharedStore.appendVerdictLog(rec(0, raw: .green))   // 2001: a past date
        let today = DailyVerdictRecord(dateISO: todayISO, rawTotal: 0, rawRecovery: 0, rawTruth: .green,
                                       rawRecoveryTruth: .green)
        SharedStore.appendVerdictLog(today)

        let log = SharedStore.loadShadowVerdictLog()
        XCTAssertNil(log.first { $0.dateISO == iso(0) }?.painLevel, "a past-date write must not carry today's pain")
        XCTAssertNotNil(log.first { $0.dateISO == todayISO }?.painLevel)
    }

    func testRepeatedWritesForTheSameDayAreIdempotent() {
        let r = rec(0, raw: .red, score: -7)
        SharedStore.appendVerdictLog(r)
        let first = SharedStore.loadShadowVerdictLog()
        SharedStore.appendVerdictLog(r)
        SharedStore.appendVerdictLog(r)
        XCTAssertEqual(SharedStore.loadShadowVerdictLog(), first)
        XCTAssertEqual(first.count, 1)
    }

    // One-time backfill: shadow log empty, verdict log populated -> one entry per verdict record.
    func testBackfillProducesOneEntryPerVerdictLogRecord() {
        seedVerdictLog([
            rec(0, raw: .green),
            rec(1, raw: .red, score: -7),
            rec(2, raw: .red, score: -7),
            rec(3, raw: .red, score: -4, sick: true),
            rec(4, raw: .yellow),
        ])
        XCTAssertTrue(SharedStore.loadShadowVerdictLog().isEmpty)

        SharedStore.backfillShadowVerdictLogIfEmpty()

        let log = SharedStore.loadShadowVerdictLog()
        XCTAssertEqual(log.count, 5)
        XCTAssertEqual(log.map(\.dateISO), (0...4).map(iso))
        XCTAssertTrue(log.allSatisfy { $0.painLevel == nil }, "backfilled entries have no pain level")
        XCTAssertEqual(log.map(\.shadowVerdict), [.green, .yellow, .red, .red, .yellow])
        XCTAssertEqual(log[2].redConfirmation, .confirmedSecondNight)
        XCTAssertEqual(log[3].redConfirmation, .symptomConfirmed, "uses the record's sick flag")
        XCTAssertTrue(log[3].sick)
    }

    func testBackfillRunsOnlyWhenTheShadowLogIsEmpty() {
        seedVerdictLog([rec(0, raw: .green), rec(1, raw: .green)])
        SharedStore.backfillShadowVerdictLogIfEmpty()
        XCTAssertEqual(SharedStore.loadShadowVerdictLog().count, 2)

        seedVerdictLog([rec(0, raw: .green), rec(1, raw: .green), rec(2, raw: .green)])
        SharedStore.backfillShadowVerdictLogIfEmpty()
        XCTAssertEqual(SharedStore.loadShadowVerdictLog().count, 2, "a non-empty shadow log is not backfilled again")
    }

    func testFirstLiveWriteBackfillsThenRecordsTheNewDay() {
        seedVerdictLog([rec(0, raw: .green), rec(1, raw: .green)])
        SharedStore.appendVerdictLog(rec(2, raw: .green))

        let log = SharedStore.loadShadowVerdictLog()
        XCTAssertEqual(log.count, 3, "two backfilled days plus today")
        XCTAssertNil(log[0].painLevel)
        XCTAssertNil(log[2].painLevel, "2001 is not today, so no pain level")
    }

    func testRetentionTrimsToNewest365() {
        XCTAssertEqual(ShadowTuning.shadowLogRetentionDays, 365)
        for day in 0..<400 { SharedStore.appendVerdictLog(rec(day, raw: .green)) }

        let log = SharedStore.loadShadowVerdictLog()
        XCTAssertEqual(log.count, 365)
        XCTAssertEqual(log.first?.dateISO, iso(35))
        XCTAssertEqual(log.last?.dateISO, iso(399))
    }

    // MUST NOT overwrite what it cannot read.
    func testCorruptShadowLogIsNeverOverwritten() {
        let corrupt = Data("{ not a shadow log".utf8)
        suite?.set(corrupt, forKey: SharedStore.shadowVerdictLogKey)
        seedVerdictLog([rec(0, raw: .green)])

        SharedStore.appendVerdictLog(rec(1, raw: .red, score: -7))
        SharedStore.backfillShadowVerdictLogIfEmpty()

        XCTAssertEqual(suite?.data(forKey: SharedStore.shadowVerdictLogKey), corrupt,
                       "undecodable bytes must survive appendVerdictLog and backfill")
        XCTAssertEqual(SharedStore.loadVerdictLog().last?.dateISO, iso(1), "the live log is still written")
    }

    func testPresentButEmptyShadowLogIsNotBackfilled() {
        suite?.set(Data("[]".utf8), forKey: SharedStore.shadowVerdictLogKey)
        seedVerdictLog([rec(0, raw: .green), rec(1, raw: .green)])
        SharedStore.backfillShadowVerdictLogIfEmpty()
        XCTAssertTrue(SharedStore.loadShadowVerdictLog().isEmpty, "backfill only when the key is absent")
    }

    // Unchanged entry: no write at all (bytes are left exactly as stored).
    func testUnchangedEntrySkipsTheSave() {
        let r = rec(0, raw: .red, score: -7)
        SharedStore.appendVerdictLog(r)
        let entries = SharedStore.loadShadowVerdictLog()
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let equivalentButDifferentBytes = try! enc.encode(entries)
        suite?.set(equivalentButDifferentBytes, forKey: SharedStore.shadowVerdictLogKey)

        SharedStore.appendVerdictLog(r)

        XCTAssertEqual(suite?.data(forKey: SharedStore.shadowVerdictLogKey), equivalentButDifferentBytes,
                       "an equal entry must not rewrite the log")
    }

    // Day arithmetic across the US fall-back date (2026-11-01 is 25 hours long).
    func testPriorDayAcrossFallBack() {
        for ymd in ["2026-10-31", "2026-11-01", "2026-11-02"] {
            SharedStore.appendVerdictLog(DailyVerdictRecord(dateISO: ymd, rawTotal: -8, rawRecovery: -8,
                                                            rawTruth: .red, rawRecoveryTruth: .red))
        }
        let log = SharedStore.loadShadowVerdictLog()
        XCTAssertEqual(log.map(\.dateISO), ["2026-10-31", "2026-11-01", "2026-11-02"])
        XCTAssertNil(log[0].priorDayRecoveryTruth)
        XCTAssertEqual(log[1].priorDayRecoveryTruth, .red, "2026-11-01 sees 2026-10-31")
        XCTAssertEqual(log[2].priorDayRecoveryTruth, .red, "2026-11-02 sees 2026-11-01, the 25-hour day")
        XCTAssertEqual(log[1].redConfirmation, .confirmedSecondNight)
        XCTAssertEqual(log[2].redConfirmation, .confirmedSecondNight)
    }

    // Tolerant decoding.
    func testV1PayloadMissingOptionalKeysStillDecodes() throws {
        let v1 = """
        [{"dateISO":"2001-01-01","rawTruth":"red","rawTotal":-8,"shadowVerdict":"yellow",
          "someFutureKey":123}]
        """
        let decoded = try JSONDecoder().decode([ShadowVerdictRecord].self, from: Data(v1.utf8))
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].shadowVerdict, .yellow)
        XCTAssertNil(decoded[0].rawRecoveryTruth)
        XCTAssertNil(decoded[0].rawRecovery)
        XCTAssertNil(decoded[0].painLevel)
        XCTAssertNil(decoded[0].priorDayRecoveryTruth)
        XCTAssertNil(decoded[0].redConfirmation)
        XCTAssertFalse(decoded[0].sick)
    }

    func testUnknownConfirmationCaseDoesNotPoisonTheLog() throws {
        let future = """
        [{"dateISO":"2001-01-01","rawTruth":"red","rawTotal":-8,"shadowVerdict":"red",
          "redConfirmation":"someNewCase"}]
        """
        let decoded = try JSONDecoder().decode([ShadowVerdictRecord].self, from: Data(future.utf8))
        XCTAssertNil(decoded[0].redConfirmation)
    }

    func testShadowLogDoesNotTouchTheVerdictLog() {
        SharedStore.appendVerdictLog(rec(0, raw: .red, score: -7))
        let verdict = SharedStore.loadVerdictLog()
        XCTAssertEqual(verdict.count, 1)
        XCTAssertEqual(verdict[0].rawTruth, .red, "the live record keeps its live verdict")
    }

    func testDumpLineFormat() {
        SharedStore.appendVerdictLog(DailyVerdictRecord(
            dateISO: iso(0), rawTotal: -8, rawRecovery: -6, rawTruth: .red,
            rhrUp4: true, sleepShort1: true, rawRecoveryTruth: .red))
        let lines = SharedStore.dumpShadowVerdictLog()
        XCTAssertEqual(lines, ["\(iso(0)) | red | red | yellow | unconfirmed | total=-8 | recovery=-6 | [rhrUp3,sleepShort1]"])
    }
}
