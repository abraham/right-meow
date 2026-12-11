import Domain
import Foundation
import Testing

@Suite("Prioritization spec stays in sync with signal definitions")
struct RankingSpecTests {
    private struct SpecRow {
        let weightLabel: String
        let severity: String
    }

    /// Rows of the §6.1 signal and §6.2 modifier tables in docs/prioritization-engine.md, keyed by signal ID.
    private static func specRows() throws -> [String: SpecRow] {
        // macos/Tests/DomainTests/RankingSpecTests.swift -> 4 levels up = repository root
        let specURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/prioritization-engine.md")
        let spec = try String(contentsOf: specURL, encoding: .utf8)
        let boldNumber = /\*\*([+-]\d+)\*\*/
        var rows: [String: SpecRow] = [:]
        var inSignalTable = false
        for line in spec.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("| Signal ID |") || line.hasPrefix("| Modifier ID |") {
                inSignalTable = true
                continue
            }
            guard inSignalTable, line.hasPrefix("|") else {
                inSignalTable = false
                continue
            }
            let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 4, cells[0].hasPrefix("`") else { continue }
            let id = cells[0].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            let weights = cells[2].matches(of: boldNumber).map { String($0.1) }
            rows[id] = SpecRow(
                weightLabel: weights.joined(separator: "…"),
                severity: cells[3].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            )
        }
        return rows
    }

    @Test("§6.1 and §6.2 list every signal and modifier with its definition's weight and severity")
    func tablesMatchDefinitions() throws {
        let rows = try Self.specRows()
        let definitions = RankingPolicy.allSignals.filter { $0.id != .timeAdjustment }
        #expect(Set(rows.keys) == Set(definitions.map(\.id.rawValue)))
        for definition in definitions {
            let row = rows[definition.id.rawValue]
            #expect(row?.weightLabel == definition.weight.label, "\(definition.id.rawValue) weight")
            #expect(row?.severity == definition.severity.rawValue, "\(definition.id.rawValue) severity")
        }
    }
}
