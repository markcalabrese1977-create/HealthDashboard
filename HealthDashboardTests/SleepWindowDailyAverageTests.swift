import XCTest
@testable import HealthDashboard

// S3 C — oxygenSaturation was nil because its samples have zero duration (516 samples, all 0.0 s, source iPhone)
// and the duration-weighted average gave them zero weight. The plain mean is used for that metric only.
final class SleepWindowDailyAverageTests: XCTestCase {

    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }
    private func at(_ day: Int, _ hour: Double) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day))!.addingTimeInterval(hour * 3600)
    }
    private func inst(_ day: Int, _ hour: Double, _ v: Double) -> WindowSample {
        WindowSample(start: at(day, hour), end: at(day, hour), value: v)
    }
    private func avg(_ s: [WindowSample], _ mode: SleepWindowDailyAverage.Mode) -> [String: Double] {
        SleepWindowDailyAverage.dailyAverages(s, widenedStart: at(1, -14), end: at(20, 0), mode: mode, calendar: cal)
    }

    func testZeroDurationSamplesPlainMeanIsTheirMeanNotNil() {
        // 12/05 23:00, 12/06 02:00, 12/06 09:00 all fall in the noon-to-noon window labelled 12/06.
        let out = avg([inst(5, 23, 96), inst(6, 2, 98), inst(6, 9, 97)], .plainMean)
        XCTAssertEqual(try XCTUnwrap(out["2026-12-06"]), 97, accuracy: 1e-9)
        XCTAssertEqual(out.count, 1)
    }

    func testFractionValuesAreAveragedAsGiven() {
        let out = avg([inst(6, 2, 0.96), inst(6, 3, 0.98)], .plainMean)
        XCTAssertEqual(try XCTUnwrap(out["2026-12-06"]), 0.97, accuracy: 1e-9)
    }

    func testDayWithNoSamplesStaysNil() {
        let out = avg([inst(6, 2, 97)], .plainMean)
        XCTAssertNil(out["2026-12-07"])
        XCTAssertNil(out["2026-12-05"])
        XCTAssertTrue(avg([], .plainMean).isEmpty)
    }

    func testNoonBoundarySplitsTheDays() {
        // 11:59 belongs to the window labelled that day, 12:00 to the next.
        let out = avg([inst(6, 11.98, 90), inst(6, 12, 100)], .plainMean)
        XCTAssertEqual(try XCTUnwrap(out["2026-12-06"]), 90, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(out["2026-12-07"]), 100, accuracy: 1e-9)
    }

    func testDurationWeightedPathStillWeightsByDurationAndDropsZeroDuration() {
        // 1 h at 36.0 and 3 h at 37.0 on the same night: weighted mean 36.75. A zero-duration sample adds nothing.
        let s = [WindowSample(start: at(6, 1), end: at(6, 2), value: 36.0),
                 WindowSample(start: at(6, 3), end: at(6, 6), value: 37.0),
                 inst(6, 4, 99)]
        let out = avg(s, .durationWeighted)
        XCTAssertEqual(try XCTUnwrap(out["2026-12-06"]), 36.75, accuracy: 1e-9)
        XCTAssertNil(avg([inst(6, 2, 97)], .durationWeighted)["2026-12-06"], "the old behaviour for instantaneous samples is unchanged here")
    }

    func testDurationWeightedSplitsASampleAcrossNoon() {
        // 11:00-13:00: one hour in the window labelled 12/06, one in 12/07.
        let out = avg([WindowSample(start: at(6, 11), end: at(6, 13), value: 5)], .durationWeighted)
        XCTAssertEqual(try XCTUnwrap(out["2026-12-06"]), 5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(out["2026-12-07"]), 5, accuracy: 1e-9)
    }
}
