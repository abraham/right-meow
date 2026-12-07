import Foundation

package enum GherkinParseError: Error, Equatable, CustomStringConvertible, Sendable {
    case missingFeatureHeader(file: String)
    case unexpectedLine(file: String, line: Int, content: String)
    case emptyExamplesTable(file: String, line: Int)

    package var description: String {
        switch self {
        case .missingFeatureHeader(let file):
            "\(file): Missing 'Feature:' declaration"
        case .unexpectedLine(let file, let line, let content):
            "\(file):\(line): Unexpected Gherkin line: \(content)"
        case .emptyExamplesTable(let file, let line):
            "\(file):\(line): Examples table must have a header and at least one row"
        }
    }
}

package struct GherkinStep: Equatable, Sendable {
    package let keyword: String
    package let text: String
    package let line: Int
    package let docString: String?
    package let dataTable: [[String]]

    package init(
        keyword: String,
        text: String,
        line: Int,
        docString: String? = nil,
        dataTable: [[String]] = []
    ) {
        self.keyword = keyword
        self.text = text
        self.line = line
        self.docString = docString
        self.dataTable = dataTable
    }
}

package struct GherkinScenario: Equatable, Sendable {
    package let name: String
    package let tags: [String]
    package let line: Int
    package let steps: [GherkinStep]
}

package struct GherkinFeature: Equatable, Sendable {
    package let uri: String
    package let name: String
    package let tags: [String]
    package let line: Int
    package let backgroundSteps: [GherkinStep]
    package let scenarios: [GherkinScenario]
}

/// Pure Swift Gherkin `.feature` parser supporting Feature, Background, Scenario, Scenario Outline + Examples,
/// tags, data tables, and doc strings.
package enum GherkinParser {
    private static let stepPrefixes = ["Given ", "When ", "Then ", "And ", "But "]

    package static func parse(contents: String, uri: String) throws -> GherkinFeature {
        let rawLines = contents.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n", omittingEmptySubsequences: false
        ).map(String.init)

        var featureName: String?
        var featureLine = 1
        var featureTags: [String] = []
        var pendingTags: [String] = []

        var backgroundSteps: [GherkinStep] = []
        var scenarios: [GherkinScenario] = []

        enum Section {
            case none
            case featureHeader
            case background
            case scenario(name: String, tags: [String], line: Int, isOutline: Bool, steps: [GherkinStep])
            case examples(
                name: String, tags: [String], line: Int, steps: [GherkinStep], rows: [[String]], examplesLine: Int)
        }

        var section: Section = .none

        func flushSection() throws {
            switch section {
            case .none, .featureHeader, .background:
                break
            case .scenario(let name, let tags, let line, _, let steps):
                scenarios.append(GherkinScenario(name: name, tags: tags, line: line, steps: steps))
            case .examples(let name, let tags, let line, let steps, let rows, let exLine):
                guard rows.count >= 2 else {
                    throw GherkinParseError.emptyExamplesTable(file: uri, line: exLine)
                }
                let headers = rows[0]
                for (rowIdx, values) in rows.dropFirst().enumerated() {
                    let expandedSteps = steps.map { step -> GherkinStep in
                        var newText = step.text
                        for (colIdx, header) in headers.enumerated() where colIdx < values.count {
                            newText = newText.replacingOccurrences(of: "<\(header)>", with: values[colIdx])
                        }
                        return GherkinStep(
                            keyword: step.keyword,
                            text: newText,
                            line: step.line,
                            docString: step.docString,
                            dataTable: step.dataTable
                        )
                    }
                    scenarios.append(
                        GherkinScenario(
                            name: "\(name) [Example \(rowIdx + 1)]",
                            tags: tags,
                            line: line,
                            steps: expandedSteps
                        )
                    )
                }
            }
            section = .none
        }

        var index = 0
        while index < rawLines.count {
            let lineNum = index + 1
            let trimmed = rawLines[index].trimmingCharacters(in: .whitespaces)
            index += 1

            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }

            // Tags line
            if trimmed.hasPrefix("@") {
                let tags = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
                pendingTags.append(contentsOf: tags)
                continue
            }

            // Feature header
            if trimmed.hasPrefix("Feature:") {
                featureName = String(trimmed.dropFirst("Feature:".count)).trimmingCharacters(in: .whitespaces)
                featureLine = lineNum
                featureTags = pendingTags
                pendingTags = []
                section = .featureHeader
                continue
            }

            // Background
            if trimmed.hasPrefix("Background:") {
                try flushSection()
                pendingTags = []
                section = .background
                continue
            }

            // Scenario Outline
            if trimmed.hasPrefix("Scenario Outline:") || trimmed.hasPrefix("Scenario Template:") {
                try flushSection()
                let prefix = trimmed.hasPrefix("Scenario Outline:") ? "Scenario Outline:" : "Scenario Template:"
                let name = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                section = .scenario(
                    name: name, tags: featureTags + pendingTags, line: lineNum, isOutline: true, steps: [])
                pendingTags = []
                continue
            }

            // Scenario
            if trimmed.hasPrefix("Scenario:") {
                try flushSection()
                let name = String(trimmed.dropFirst("Scenario:".count)).trimmingCharacters(in: .whitespaces)
                section = .scenario(
                    name: name, tags: featureTags + pendingTags, line: lineNum, isOutline: false, steps: [])
                pendingTags = []
                continue
            }

            // Examples
            if trimmed.hasPrefix("Examples:") {
                if case .scenario(let name, let tags, let line, _, let steps) = section {
                    section = .examples(
                        name: name, tags: tags, line: line, steps: steps, rows: [], examplesLine: lineNum)
                    continue
                }
                throw GherkinParseError.unexpectedLine(file: uri, line: lineNum, content: trimmed)
            }

            // Table row (either Examples row or step data table)
            if trimmed.hasPrefix("|") {
                let cells = parseTableRow(trimmed)
                switch section {
                case .examples(let name, let tags, let line, let steps, var rows, let exLine):
                    rows.append(cells)
                    section = .examples(
                        name: name, tags: tags, line: line, steps: steps, rows: rows, examplesLine: exLine)
                case .background:
                    if let last = backgroundSteps.popLast() {
                        backgroundSteps.append(
                            GherkinStep(
                                keyword: last.keyword, text: last.text, line: last.line, docString: last.docString,
                                dataTable: last.dataTable + [cells]))
                    }
                case .scenario(let name, let tags, let line, let isOutline, var steps):
                    if let last = steps.popLast() {
                        steps.append(
                            GherkinStep(
                                keyword: last.keyword, text: last.text, line: last.line, docString: last.docString,
                                dataTable: last.dataTable + [cells]))
                    }
                    section = .scenario(name: name, tags: tags, line: line, isOutline: isOutline, steps: steps)
                default:
                    throw GherkinParseError.unexpectedLine(file: uri, line: lineNum, content: trimmed)
                }
                continue
            }

            // Doc string (""") — strip opening delimiter indentation per Gherkin spec.
            if trimmed.hasPrefix("\"\"\"") {
                let indentCount = rawLines[index - 1].prefix { $0 == " " || $0 == "\t" }.count
                var buffer: [String] = []
                while index < rawLines.count {
                    let rawLine = rawLines[index]
                    let nextTrimmed = rawLine.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.hasPrefix("\"\"\"") {
                        index += 1
                        break
                    }
                    let stripped =
                        rawLine.count >= indentCount
                        ? String(rawLine.dropFirst(indentCount))
                        : rawLine.trimmingCharacters(in: .whitespaces)
                    buffer.append(stripped)
                    index += 1
                }
                let doc = buffer.joined(separator: "\n")
                switch section {
                case .background:
                    if let last = backgroundSteps.popLast() {
                        backgroundSteps.append(
                            GherkinStep(
                                keyword: last.keyword, text: last.text, line: last.line, docString: doc,
                                dataTable: last.dataTable))
                    }
                case .scenario(let name, let tags, let line, let isOutline, var steps):
                    if let last = steps.popLast() {
                        steps.append(
                            GherkinStep(
                                keyword: last.keyword, text: last.text, line: last.line, docString: doc,
                                dataTable: last.dataTable))
                    }
                    section = .scenario(name: name, tags: tags, line: line, isOutline: isOutline, steps: steps)
                default:
                    throw GherkinParseError.unexpectedLine(file: uri, line: lineNum, content: trimmed)
                }
                continue
            }

            // Step line
            if let prefix = stepPrefixes.first(where: { trimmed.hasPrefix($0) }) {
                let keyword = prefix.trimmingCharacters(in: .whitespaces)
                let text = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                let step = GherkinStep(keyword: keyword, text: text, line: lineNum)
                switch section {
                case .background:
                    backgroundSteps.append(step)
                case .scenario(let name, let tags, let line, let isOutline, var steps):
                    steps.append(step)
                    section = .scenario(name: name, tags: tags, line: line, isOutline: isOutline, steps: steps)
                default:
                    throw GherkinParseError.unexpectedLine(file: uri, line: lineNum, content: trimmed)
                }
                continue
            }

            // Free-form description lines under Feature: are allowed.
            if case .featureHeader = section {
                continue
            }

            throw GherkinParseError.unexpectedLine(file: uri, line: lineNum, content: trimmed)
        }

        try flushSection()

        guard let featureName else {
            throw GherkinParseError.missingFeatureHeader(file: uri)
        }

        return GherkinFeature(
            uri: uri,
            name: featureName,
            tags: featureTags,
            line: featureLine,
            backgroundSteps: backgroundSteps,
            scenarios: scenarios
        )
    }

    private static func parseTableRow(_ line: String) -> [String] {
        var trimmed = line
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
    }
}
