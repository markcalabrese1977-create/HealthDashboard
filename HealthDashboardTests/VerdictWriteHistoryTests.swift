import XCTest
@testable import HealthDashboard

// DEBUG-only write history: one line per verdict-log write, capped at 200. Observability only.

final class VerdictWriteHistoryTests: XCTestCase {

    private func record(_ iso: String = "2026-12-04", truth: ReadinessStatus = .green, recoveryTruth: ReadinessStatus = .green,
                        recovery: Int? = -1, total: Int = -1, sick: Bool = false, hrvDown10: Bool = false) -> DailyVerdictRecord {
        DailyVerdictRecord(dateISO: iso, rawTotal: total, rawRecovery: recovery, rawTruth: truth,
                           hrvDown10: hrvDown10, sick: sick, rawRecoveryTruth: recoveryTruth)
    }

    func testEntryCarriesEveryReportedField() {
        let e = VerdictWriteHistory.entry(for: record(truth: .yellow, recoveryTruth: .yellow, recovery: -5, total: -5, sick: true),
                                          pain: 3, at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(e.dateISO, "2026-12-04")
        XCTAssertEqual(e.rawTruth, "yellow")
        XCTAssertEqual(e.rawRecoveryTruth, "yellow")
        XCTAssertEqual(e.flags, ["sick"])
        XCTAssertEqual(e.recovery, -5)
        XCTAssertEqual(e.total, -5)
        XCTAssertEqual(e.pain, 3)
        XCTAssertTrue(e.sick)
    }

    func testLineFormat() {
        let utc = TimeZone(identifier: "UTC")!
        let none = VerdictWriteHistory.entry(for: record(), pain: 0, at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(VerdictWriteHistory.line(none, timeZone: utc),
                       "  1970-01-01 00:00:00 GMT | 2026-12-04 | raw=green recoveryTruth=green | recovery=-1 total=-1 load=n/a | [—] | manual pain=0 sick=false")
        let some = VerdictWriteHistory.entry(for: record(truth: .yellow, recovery: nil, total: -5, sick: true, hrvDown10: true),
                                             pain: 2, at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(VerdictWriteHistory.line(some, timeZone: utc),
                       "  1970-01-01 00:00:00 GMT | 2026-12-04 | raw=yellow recoveryTruth=green | recovery=nil total=-5 load=n/a | [hrvDown10,sick] | manual pain=2 sick=true")
    }

    func testAppendKeepsOrderAndTheNewest200() {
        var list: [VerdictWriteEntry] = []
        for i in 0..<250 {
            list = VerdictWriteHistory.appended(list, VerdictWriteHistory.entry(for: record(total: i), pain: 0,
                                                                                at: Date(timeIntervalSince1970: Double(i))))
        }
        XCTAssertEqual(list.count, 200)
        XCTAssertEqual(list.first?.total, 50)
        XCTAssertEqual(list.last?.total, 249)
    }

    // Two writes for the same day: the verdict log keeps one record, the history keeps both.
    func testEveryWriteIsKeptEvenWhenTheDayIsUpserted() {
        let suite = UserDefaults(suiteName: SharedStore.appGroupID)
        let savedHistory = suite?.data(forKey: SharedStore.verdictWriteHistoryKey)
        let savedLog = suite?.data(forKey: SharedStore.verdictLogKey)
        let savedShadow = suite?.data(forKey: SharedStore.shadowVerdictLogKey)
        suite?.removeObject(forKey: SharedStore.verdictWriteHistoryKey)
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        defer {
            if let savedHistory { suite?.set(savedHistory, forKey: SharedStore.verdictWriteHistoryKey) } else { suite?.removeObject(forKey: SharedStore.verdictWriteHistoryKey) }
            if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) } else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
            if let savedShadow { suite?.set(savedShadow, forKey: SharedStore.shadowVerdictLogKey) } else { suite?.removeObject(forKey: SharedStore.shadowVerdictLogKey) }
        }

        SharedStore.appendVerdictLog(record(truth: .green, recoveryTruth: .green, recovery: -1, total: -1))
        SharedStore.appendVerdictLog(record(truth: .yellow, recoveryTruth: .yellow, recovery: -5, total: -5, sick: true))

        XCTAssertEqual(SharedStore.loadVerdictLog().filter { $0.dateISO == "2026-12-04" }.count, 1)
        let history = SharedStore.loadVerdictWriteHistory()
        XCTAssertEqual(history.map(\.rawTruth), ["green", "yellow"])
        XCTAssertEqual(history.map(\.total), [-1, -5])
        XCTAssertEqual(SharedStore.dumpVerdictWriteHistory().count, 2)
    }

    // A suppressed evaluation (weekly summary) writes nothing, so it adds no history line.
    func testSuppressedEvaluationAddsNoLine() {
        let suite = UserDefaults(suiteName: SharedStore.appGroupID)
        let savedHistory = suite?.data(forKey: SharedStore.verdictWriteHistoryKey)
        suite?.removeObject(forKey: SharedStore.verdictWriteHistoryKey)
        defer {
            if let savedHistory { suite?.set(savedHistory, forKey: SharedStore.verdictWriteHistoryKey) } else { suite?.removeObject(forKey: SharedStore.verdictWriteHistoryKey) }
        }
        VerdictPersistence.withSuppressedPersistence { SharedStore.appendVerdictLog(record()) }
        XCTAssertTrue(SharedStore.loadVerdictWriteHistory().isEmpty)
    }

    // MARK: Change-only appends

    func testThreeIdenticalWritesGiveOneLineAndAChangeAddsASecond() {
        let suite = UserDefaults(suiteName: SharedStore.appGroupID)
        let savedHistory = suite?.data(forKey: SharedStore.verdictWriteHistoryKey)
        let savedLog = suite?.data(forKey: SharedStore.verdictLogKey)
        let savedShadow = suite?.data(forKey: SharedStore.shadowVerdictLogKey)
        suite?.removeObject(forKey: SharedStore.verdictWriteHistoryKey)
        suite?.removeObject(forKey: SharedStore.verdictLogKey)
        defer {
            if let savedHistory { suite?.set(savedHistory, forKey: SharedStore.verdictWriteHistoryKey) } else { suite?.removeObject(forKey: SharedStore.verdictWriteHistoryKey) }
            if let savedLog { suite?.set(savedLog, forKey: SharedStore.verdictLogKey) } else { suite?.removeObject(forKey: SharedStore.verdictLogKey) }
            if let savedShadow { suite?.set(savedShadow, forKey: SharedStore.shadowVerdictLogKey) } else { suite?.removeObject(forKey: SharedStore.shadowVerdictLogKey) }
        }
        for _ in 0..<3 { SharedStore.appendVerdictLog(record()) }
        XCTAssertEqual(SharedStore.loadVerdictWriteHistory().count, 1)
        SharedStore.appendVerdictLog(record(truth: .yellow, recoveryTruth: .yellow, recovery: -5, total: -5, sick: true))
        XCTAssertEqual(SharedStore.loadVerdictWriteHistory().map(\.rawTruth), ["green", "yellow"])
    }

    func testEachComparedFieldCountsAsAChange() {
        let base = VerdictWriteHistory.entry(for: record(), pain: 0, at: Date(timeIntervalSince1970: 0))
        func changed(_ r: DailyVerdictRecord, pain: Int = 0) -> Bool {
            let e = VerdictWriteHistory.entry(for: r, pain: pain, at: Date(timeIntervalSince1970: 99))
            return VerdictWriteHistory.appendingIfChanged([base], e).count == 2
        }
        XCTAssertFalse(changed(record()))                                  // time alone is not a change
        XCTAssertTrue(changed(record(truth: .yellow)))
        XCTAssertTrue(changed(record(recoveryTruth: .yellow)))
        XCTAssertTrue(changed(record(hrvDown10: true)))                    // flags
        XCTAssertTrue(changed(record(recovery: -2)))
        XCTAssertTrue(changed(record(total: -2)))
        XCTAssertTrue(changed(record(), pain: 3))                          // manual pain
        XCTAssertTrue(changed(record(sick: true)))                         // manual sick
    }

    // The comparison is against the last line for the SAME date, not the last line overall.
    func testComparisonIsPerDate() {
        let a = VerdictWriteHistory.entry(for: record("2026-12-03"), pain: 0, at: Date(timeIntervalSince1970: 0))
        let b = VerdictWriteHistory.entry(for: record("2026-12-04", truth: .yellow), pain: 0, at: Date(timeIntervalSince1970: 1))
        let again = VerdictWriteHistory.entry(for: record("2026-12-03"), pain: 0, at: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(VerdictWriteHistory.appendingIfChanged([a, b], again).count, 2)
    }

    // MARK: Dump scope

    func testDumpShowsTheLastThreeDatesAndTheOtherFunctionShowsAll() {
        let suite = UserDefaults(suiteName: SharedStore.appGroupID)
        let saved = suite?.data(forKey: SharedStore.verdictWriteHistoryKey)
        defer { if let saved { suite?.set(saved, forKey: SharedStore.verdictWriteHistoryKey) } else { suite?.removeObject(forKey: SharedStore.verdictWriteHistoryKey) } }
        var list: [VerdictWriteEntry] = []
        for (i, d) in ["2026-12-01", "2026-12-02", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-04"].enumerated() {
            list = VerdictWriteHistory.appended(list, VerdictWriteHistory.entry(for: record(d, total: i), pain: 0, at: Date(timeIntervalSince1970: Double(i))))
        }
        suite?.set(try? JSONEncoder().encode(list), forKey: SharedStore.verdictWriteHistoryKey)

        let recent = SharedStore.dumpVerdictWriteHistory()
        XCTAssertEqual(recent.count, 5)                                    // 12-02 (2) + 12-03 (1) + 12-04 (2)
        XCTAssertFalse(recent.contains { $0.contains("| 2026-12-01 |") })
        XCTAssertEqual(SharedStore.dumpAllVerdictWriteHistory().count, 6)
    }
}
