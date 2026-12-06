import XCTest

// Keeps HealthDashboard-Build-Plan.md from drifting. The plan is read from disk through #filePath
// (tests run on the simulator, which shares the host filesystem). Git facts do not belong in the
// plan: scripts/plan-status.sh prints them. A passed Review-by date fails the suite on purpose.

final class BuildPlanStructureTests: XCTestCase {

    private static let requiredSections = ["Now", "Next", "Gates", "Follow-ups", "Decisions", "Specs"]
    private static let maxLinesExcludingSpecs = 200

    private func planLines() throws -> [String] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("HealthDashboard-Build-Plan.md")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw XCTSkip("Build plan not readable at \(url.path)")
        }
        return text.components(separatedBy: "\n")
    }

    /// Line index ranges per "## " section. Lines before the first heading are the preamble.
    private func sections(_ lines: [String]) -> [(name: String, range: Range<Int>)] {
        var starts: [(String, Int)] = []
        for (i, l) in lines.enumerated() where l.hasPrefix("## ") {
            starts.append((String(l.dropFirst(3)).trimmingCharacters(in: .whitespaces), i))
        }
        return starts.enumerated().map { idx, s in
            let end = idx + 1 < starts.count ? starts[idx + 1].1 : lines.count
            return (s.0, s.1..<end)
        }
    }

    private func isValidDate(_ s: String) -> Bool {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        f.isLenient = false
        guard s.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return false }
        return f.date(from: s) != nil
    }

    private func todayISO() -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    private struct GateRow { let gate: String; let exit: String; let reviewBy: String }

    private func gateRows(_ lines: [String]) -> [GateRow] {
        guard let gates = sections(lines).first(where: { $0.name == "Gates" }) else { return [] }
        var rows: [GateRow] = []
        for l in lines[gates.range] where l.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
            var cells = l.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if cells.first == "" { cells.removeFirst() }
            if cells.last == "" { cells.removeLast() }
            // Skip the header and the |---|---| separator.
            if cells.first == "Gate" { continue }
            if cells.allSatisfy({ $0.allSatisfy { $0 == "-" || $0 == ":" } }) { continue }
            rows.append(GateRow(gate: cells.first ?? "",
                                exit: cells.count > 2 ? cells[2] : "",
                                reviewBy: cells.count > 3 ? cells[3] : ""))
        }
        return rows
    }

    func testRequiredSectionsExist() throws {
        let names = Set(sections(try planLines()).map(\.name))
        for r in Self.requiredSections {
            XCTAssertTrue(names.contains(r), "Build plan is missing the required section '## \(r)'")
        }
    }

    func testEveryGateHasExitCriterionAndValidReviewByDate() throws {
        let rows = gateRows(try planLines())
        XCTAssertFalse(rows.isEmpty, "Gates table has no rows")
        let placeholders: Set<String> = ["", "-", "—", "tbd", "TBD", "?"]
        for r in rows {
            XCTAssertFalse(placeholders.contains(r.exit), "Gate '\(r.gate)' has no exit criterion")
            XCTAssertTrue(isValidDate(r.reviewBy),
                          "Gate '\(r.gate)' has no valid Review-by date (want YYYY-MM-DD, got '\(r.reviewBy)')")
        }
    }

    func testNoReviewByDateHasPassed() throws {
        let today = todayISO()
        for r in gateRows(try planLines()) where isValidDate(r.reviewBy) {
            XCTAssertGreaterThanOrEqual(
                r.reviewBy, today,
                "Gate '\(r.gate)' review-by \(r.reviewBy) has passed (today \(today)): add a Decisions entry and set a new date")
        }
    }

    func testNoHashOutsideDecisionsAndSpecs() throws {
        let lines = try planLines()
        let allowed = Set(sections(lines).filter { $0.name == "Decisions" || $0.name == "Specs" }
            .flatMap { Array($0.range) })
        // 7-40 hex characters with at least one digit and one letter (skips words like "defaced").
        let pattern = #"\b(?=[0-9a-f]*[0-9])(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}\b"#
        let re = try NSRegularExpression(pattern: pattern)
        for (i, l) in lines.enumerated() where !allowed.contains(i) {
            let ns = l as NSString
            if let m = re.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) {
                XCTFail("Line \(i + 1) has a commit hash '\(ns.substring(with: m.range))' outside Decisions/Specs; use scripts/plan-status.sh")
            }
        }
    }

    func testPlanIsNotLongerThanLimitExcludingSpecs() throws {
        let lines = try planLines()
        let specs = sections(lines).first(where: { $0.name == "Specs" })?.range.count ?? 0
        let counted = lines.count - specs
        XCTAssertLessThanOrEqual(counted, Self.maxLinesExcludingSpecs,
                                 "Build plan is \(counted) lines excluding Specs (limit \(Self.maxLinesExcludingSpecs)); move history to the Archive")
    }
}
