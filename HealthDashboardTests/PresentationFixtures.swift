import Foundation
@testable import HealthDashboard

// Shared fixtures for the ui-consistency presentation tests. Histories are real consecutive days ending
// 2026-12-05; the engine is driven through the real evaluate() with verdict-log persistence suppressed.
enum PresentationFixtures {

    static func iso(daysBeforeEnd n: Int) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let end = cal.date(from: DateComponents(year: 2026, month: 12, day: 5))!
        let d = cal.date(byAdding: .day, value: -n, to: end)!
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// `priorDays` baseline days (oldest first) then one "today" point (dayISO 2026-12-05).
    static func history(priorDays: Int = 28,
                        prior: (Int, inout DailyHealthPoint) -> Void,
                        today: (inout DailyHealthPoint) -> Void) -> [DailyHealthPoint] {
        var out: [DailyHealthPoint] = []
        for i in 0..<priorDays {
            var p = DailyHealthPoint(dayISO: iso(daysBeforeEnd: priorDays - i))
            prior(i, &p)
            out.append(p)
        }
        var t = DailyHealthPoint(dayISO: iso(daysBeforeEnd: 0))
        today(&t)
        out.append(t)
        return out
    }

    static func evaluate(_ history: [DailyHealthPoint],
                         manual: ManualReadinessInputs = ManualReadinessInputs(painLevel: 0, isSick: false)) -> ReadinessResult {
        VerdictPersistence.withSuppressedPersistence {
            ReadinessEngine.evaluate(history: history, manual: manual)
        }
    }

    /// -1 / 0 / +1: the sign of the engine's score for one signal, read from the driver it emits
    /// (the engine adds a driver for any non-zero score, positive or negative).
    static func engineSign(_ r: ReadinessResult, driver label: String) -> Int {
        guard let d = r.drivers.first(where: { $0.label == label }) else { return 0 }
        return d.isNegative ? -1 : 1
    }
}
