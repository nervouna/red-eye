import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum ToolStepStatus: String, Equatable, Sendable {
    case requested = "Requested"
    case active = "Running"
    case finished = "Finished"
    case failed = "Failed"
}

struct DiffLine: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case context
        case added
        case removed
    }

    let kind: Kind
    let text: String
}

struct DiffHunk: Equatable, Sendable {
    let lines: [DiffLine]
    let addedCount: Int
    let removedCount: Int
}

struct ToolEditChange: Equatable, Sendable {
    let oldText: String
    let newText: String
}

struct ToolParameter: Equatable, Sendable {
    let key: String
    let value: String
}

enum ToolStepDetail: Equatable, Sendable {
    case read(path: String, lineRange: String?)
    case edit(path: String, edits: [ToolEditChange], addedLines: Int, removedLines: Int)
    case write(path: String, lineCount: Int, content: String, language: String)
    case bash(command: String)
    case search(pattern: String?, scope: String?, extraParameters: [ToolParameter])
    case parameters([ToolParameter])
    case rawArguments(String)
}

struct ToolStepPresentation: Equatable, Sendable {
    let verb: String
    let symbolName: String
    let target: String
    let fullTarget: String
    let badge: String?
    let detail: ToolStepDetail

    static func build(toolName: String, arguments: JSONValue?, argumentsText: String) -> ToolStepPresentation {
        let resolvedArguments = resolveArguments(arguments, fallbackText: argumentsText)
        let normalizedName = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch normalizedName {
        case "read":
            return buildRead(arguments: resolvedArguments, fallbackText: argumentsText)
        case "edit":
            return buildEdit(arguments: resolvedArguments, fallbackText: argumentsText)
        case "write":
            return buildWrite(arguments: resolvedArguments, fallbackText: argumentsText)
        case "bash":
            return buildBash(arguments: resolvedArguments, fallbackText: argumentsText)
        case "grep":
            return buildSearch(verb: "Searched", symbolName: "magnifyingglass", arguments: resolvedArguments, fallbackText: argumentsText)
        case "find":
            return buildSearch(verb: "Found", symbolName: "doc.text.magnifyingglass", arguments: resolvedArguments, fallbackText: argumentsText)
        case "ls":
            return buildList(arguments: resolvedArguments, fallbackText: argumentsText)
        default:
            return buildUnknown(toolName: toolName, arguments: resolvedArguments, fallbackText: argumentsText)
        }
    }

    static func humanizeIdentifier(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Tool" }

        if trimmed.hasPrefix("mcp__") {
            let parts = trimmed.dropFirst(5).components(separatedBy: "__").filter { !$0.isEmpty }
            if parts.count >= 2 {
                let server = formatWords(parts[0])
                let tool = formatWords(parts.dropFirst().joined(separator: " "))
                return "\(server): \(tool)"
            }
            if let single = parts.first {
                return formatWords(single)
            }
        }
        return formatWords(trimmed)
    }

    static func concisePath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed == "/" || trimmed == "." || trimmed == ".." {
            return trimmed
        }
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        if components.count <= 2 {
            return trimmed
        }
        return components.suffix(2).joined(separator: "/")
    }

    private static func resolveArguments(_ arguments: JSONValue?, fallbackText: String) -> JSONValue? {
        if let arguments {
            return arguments
        }
        let trimmed = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") || trimmed.hasPrefix("[") else {
            return nil
        }
        return try? JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8))
    }

    private static func buildRead(arguments: JSONValue?, fallbackText: String) -> ToolStepPresentation {
        guard let object = arguments?.objectValue else {
            return ToolStepPresentation(
                verb: "Read",
                symbolName: "doc.text",
                target: fallbackTarget(fallbackText),
                fullTarget: fallbackText,
                badge: nil,
                detail: fallbackText.isEmpty ? .parameters([]) : .rawArguments(fallbackText)
            )
        }
        let path = firstString(in: object, keys: ["path", "file_path", "filePath"]) ?? ""
        let range = formatLineRange(in: object)
        return ToolStepPresentation(
            verb: "Read",
            symbolName: "doc.text",
            target: concisePath(path),
            fullTarget: path,
            badge: range,
            detail: .read(path: path, lineRange: range)
        )
    }

    private static func buildEdit(arguments: JSONValue?, fallbackText: String) -> ToolStepPresentation {
        guard let object = arguments?.objectValue else {
            return ToolStepPresentation(
                verb: "Edited",
                symbolName: "pencil.line",
                target: "",
                fullTarget: "",
                badge: nil,
                detail: fallbackText.isEmpty ? .parameters([]) : .rawArguments(fallbackText)
            )
        }

        let path = firstString(in: object, keys: ["path", "file_path", "filePath"]) ?? ""
        var edits: [ToolEditChange] = []

        if let editsArray = object["edits"]?.arrayValue {
            for item in editsArray {
                guard let editObject = item.objectValue else { continue }
                let oldText = firstString(in: editObject, keys: ["oldText", "old_text", "oldString", "old_string"]) ?? ""
                let newText = firstString(in: editObject, keys: ["newText", "new_text", "newString", "new_string"]) ?? ""
                edits.append(ToolEditChange(oldText: oldText, newText: newText))
            }
        } else if let oldText = firstString(in: object, keys: ["oldText", "old_text", "oldString", "old_string"]),
                  let newText = firstString(in: object, keys: ["newText", "new_text", "newString", "new_string"]) {
            edits.append(ToolEditChange(oldText: oldText, newText: newText))
        }

        var added = 0
        var removed = 0
        for edit in edits {
            let counts = InlineDiffBuilder.summarizeLineCounts(oldText: edit.oldText, newText: edit.newText)
            added += counts.added
            removed += counts.removed
        }
        let badge = formatDiffBadge(added: added, removed: removed)

        return ToolStepPresentation(
            verb: "Edited",
            symbolName: "pencil.line",
            target: concisePath(path),
            fullTarget: path,
            badge: badge,
            detail: .edit(path: path, edits: edits, addedLines: added, removedLines: removed)
        )
    }

    private static func buildWrite(arguments: JSONValue?, fallbackText: String) -> ToolStepPresentation {
        guard let object = arguments?.objectValue else {
            return ToolStepPresentation(
                verb: "Wrote",
                symbolName: "doc.badge.plus",
                target: "",
                fullTarget: "",
                badge: nil,
                detail: fallbackText.isEmpty ? .parameters([]) : .rawArguments(fallbackText)
            )
        }

        let path = firstString(in: object, keys: ["path", "file_path", "filePath"]) ?? ""
        let content = firstString(in: object, keys: ["content", "text"]) ?? ""
        let lines = countLogicalLines(content)
        let badge: String? = object["content"] != nil || object["text"] != nil
            ? (lines == 1 ? "1 line" : "\(lines) lines")
            : nil

        return ToolStepPresentation(
            verb: "Wrote",
            symbolName: "doc.badge.plus",
            target: concisePath(path),
            fullTarget: path,
            badge: badge,
            detail: .write(
                path: path,
                lineCount: lines,
                content: content,
                language: CodeSyntaxHighlighter.languageForPath(path)
            )
        )
    }

    private static func buildBash(arguments: JSONValue?, fallbackText: String) -> ToolStepPresentation {
        guard let object = arguments?.objectValue else {
            let trimmed = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
            return ToolStepPresentation(
                verb: "Ran",
                symbolName: "terminal",
                target: conciseCommand(trimmed),
                fullTarget: trimmed,
                badge: nil,
                detail: trimmed.isEmpty ? .parameters([]) : .rawArguments(trimmed)
            )
        }
        let command = firstString(in: object, keys: ["command", "cmd"]) ?? ""
        return ToolStepPresentation(
            verb: "Ran",
            symbolName: "terminal",
            target: conciseCommand(command),
            fullTarget: command,
            badge: nil,
            detail: .bash(command: command)
        )
    }

    private static func buildSearch(
        verb: String,
        symbolName: String,
        arguments: JSONValue?,
        fallbackText: String
    ) -> ToolStepPresentation {
        guard let object = arguments?.objectValue else {
            return ToolStepPresentation(
                verb: verb,
                symbolName: symbolName,
                target: fallbackTarget(fallbackText),
                fullTarget: fallbackText,
                badge: nil,
                detail: fallbackText.isEmpty ? .parameters([]) : .rawArguments(fallbackText)
            )
        }
        let pattern = firstString(in: object, keys: ["pattern", "query", "name"])
        let scope = firstString(in: object, keys: ["path", "directory", "glob"])
        let excludedKeys: Set<String> = ["pattern", "query", "name", "path", "directory", "glob"]
        let extra = extractParameters(from: object, excluding: excludedKeys)

        let conciseScope = scope.map(concisePath)
        let target: String
        if let pattern, !pattern.isEmpty, let conciseScope, !conciseScope.isEmpty {
            target = "\(pattern) in \(conciseScope)"
        } else if let pattern, !pattern.isEmpty {
            target = pattern
        } else if let conciseScope, !conciseScope.isEmpty {
            target = conciseScope
        } else {
            target = ""
        }

        let fullTarget: String
        if let pattern, !pattern.isEmpty, let scope, !scope.isEmpty {
            fullTarget = "\(pattern) in \(scope)"
        } else {
            fullTarget = pattern ?? scope ?? ""
        }

        return ToolStepPresentation(
            verb: verb,
            symbolName: symbolName,
            target: target,
            fullTarget: fullTarget,
            badge: nil,
            detail: .search(pattern: pattern, scope: scope, extraParameters: extra)
        )
    }

    private static func buildList(arguments: JSONValue?, fallbackText: String) -> ToolStepPresentation {
        guard let object = arguments?.objectValue else {
            return ToolStepPresentation(
                verb: "Listed",
                symbolName: "folder",
                target: fallbackText.isEmpty ? "." : fallbackTarget(fallbackText),
                fullTarget: fallbackText,
                badge: nil,
                detail: fallbackText.isEmpty ? .parameters([]) : .rawArguments(fallbackText)
            )
        }
        let path = firstString(in: object, keys: ["path", "directory"])
        let extra = extractParameters(from: object, excluding: ["path", "directory"])
        let target = path.flatMap { $0.isEmpty ? nil : concisePath($0) } ?? "."
        return ToolStepPresentation(
            verb: "Listed",
            symbolName: "folder",
            target: target,
            fullTarget: path ?? ".",
            badge: nil,
            detail: .search(pattern: nil, scope: path, extraParameters: extra)
        )
    }

    private static func buildUnknown(toolName: String, arguments: JSONValue?, fallbackText: String) -> ToolStepPresentation {
        let isMCP = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("mcp__")
        let symbolName = isMCP ? "puzzlepiece.extension" : "wrench.and.screwdriver"
        let verb = humanizeIdentifier(toolName)

        guard let object = arguments?.objectValue else {
            return ToolStepPresentation(
                verb: verb,
                symbolName: symbolName,
                target: fallbackTarget(fallbackText),
                fullTarget: fallbackText,
                badge: nil,
                detail: fallbackText.isEmpty ? .parameters([]) : .rawArguments(fallbackText)
            )
        }

        let parameters = extractParameters(from: object, excluding: [])
        let target = firstString(
            in: object,
            keys: ["path", "file_path", "url", "query", "pattern", "command", "name", "title", "id"]
        ) ?? ""
        let concise = target.contains("/") && !target.contains("://") ? concisePath(target) : truncate(target, maxLength: 64)

        return ToolStepPresentation(
            verb: verb,
            symbolName: symbolName,
            target: concise,
            fullTarget: target,
            badge: nil,
            detail: .parameters(parameters)
        )
    }

    private static func extractParameters(from object: [String: JSONValue], excluding: Set<String>) -> [ToolParameter] {
        object.keys
            .filter { !excluding.contains($0) }
            .sorted()
            .map { key in
                ToolParameter(key: key, value: formatParameterValue(object[key] ?? .null))
            }
    }

    private static func formatParameterValue(_ value: JSONValue) -> String {
        switch value {
        case .null:
            return "null"
        case let .bool(flag):
            return flag ? "true" : "false"
        case let .number(num):
            if num.isFinite, num.rounded(.towardZero) == num, let intValue = Int(exactly: num) {
                return String(intValue)
            }
            return String(num)
        case let .string(text):
            return text
        case .array, .object:
            guard let data = try? JSONEncoder().encode(value),
                  let text = String(data: data, encoding: .utf8) else {
                return ""
            }
            return text
        }
    }

    private static func firstString(in object: [String: JSONValue], keys: [String]) -> String? {
        for key in keys {
            if let value = object[key]?.stringValue {
                return value
            }
        }
        return nil
    }

    private static func formatLineRange(in object: [String: JSONValue]) -> String? {
        let offset = object["offset"]?.intValue ?? object["start_line"]?.intValue ?? object["startLine"]?.intValue
        let limit = object["limit"]?.intValue
        let explicitEnd = object["end_line"]?.intValue ?? object["endLine"]?.intValue

        if let offset, let limit, limit > 0 {
            let end = offset + limit - 1
            return end == offset ? "L\(offset)" : "L\(offset)–\(end)"
        }
        if let offset, let explicitEnd {
            return explicitEnd <= offset ? "L\(offset)" : "L\(offset)–\(explicitEnd)"
        }
        if let offset {
            return "L\(offset)+"
        }
        if let limit, limit > 0 {
            return limit == 1 ? "L1" : "L1–\(limit)"
        }
        return nil
    }

    private static func formatDiffBadge(added: Int, removed: Int) -> String? {
        if added == 0 && removed == 0 {
            return nil
        }
        if added > 0 && removed > 0 {
            return "+\(added) −\(removed)"
        }
        if added > 0 {
            return "+\(added)"
        }
        return "−\(removed)"
    }

    private static func countLogicalLines(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let components = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") {
            return max(1, components.count - 1)
        }
        return components.count
    }

    private static func conciseCommand(_ command: String) -> String {
        let firstLine = command
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return truncate(firstLine, maxLength: 88)
    }

    private static func fallbackTarget(_ raw: String) -> String {
        let firstLine = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return truncate(firstLine, maxLength: 64)
    }

    private static func truncate(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength - 1)) + "…"
    }

    private static func formatWords(_ input: String) -> String {
        let spaced = splitIdentifierTokens(input)
        return spaced
            .map { word in
                guard let first = word.first else { return "" }
                return first.uppercased() + word.dropFirst().lowercased()
            }
            .joined(separator: " ")
    }

    private static func splitIdentifierTokens(_ input: String) -> [String] {
        var words: [String] = []
        var current = ""

        for ch in input {
            if ch == "_" || ch == "-" || ch.isWhitespace {
                if !current.isEmpty {
                    words.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                continue
            }
            if ch.isUppercase, let last = current.last, last.isLowercase {
                words.append(current)
                current = String(ch)
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty {
            words.append(current)
        }
        return words
    }
}

enum InlineDiffBuilder {
    private static let contextLines = 2
    private static let maxDPProduct = 250_000

    static func summarizeLineCounts(oldText: String, newText: String) -> (added: Int, removed: Int) {
        if oldText == newText {
            return (0, 0)
        }
        let oldLines = splitLines(oldText)
        let newLines = splitLines(newText)

        var prefix = 0
        while prefix < oldLines.count && prefix < newLines.count && oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (oldLines.count - prefix) && suffix < (newLines.count - prefix)
            && oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
            suffix += 1
        }

        return (
            added: newLines.count - prefix - suffix,
            removed: oldLines.count - prefix - suffix
        )
    }

    static func buildHunks(for edits: [ToolEditChange]) -> [DiffHunk] {
        edits.compactMap { edit in
            buildHunk(oldText: edit.oldText, newText: edit.newText)
        }
    }

    static func buildHunk(oldText: String, newText: String) -> DiffHunk? {
        if oldText.isEmpty && newText.isEmpty {
            return nil
        }

        let oldLines = splitLines(oldText)
        let newLines = splitLines(newText)
        let rawOps = diffOperations(oldLines: oldLines, newLines: newLines)
        let trimmedOps = trimContext(rawOps, radius: contextLines)

        let addedCount = trimmedOps.reduce(0) { $0 + ($1.kind == .added ? 1 : 0) }
        let removedCount = trimmedOps.reduce(0) { $0 + ($1.kind == .removed ? 1 : 0) }
        guard addedCount > 0 || removedCount > 0 || !trimmedOps.isEmpty else {
            return nil
        }

        return DiffHunk(lines: trimmedOps, addedCount: addedCount, removedCount: removedCount)
    }

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n")
        if text.hasSuffix("\n") && lines.last == "" {
            lines.removeLast()
        }
        return lines
    }

    private static func diffOperations(oldLines: [String], newLines: [String]) -> [DiffLine] {
        if oldLines.count * newLines.count > maxDPProduct {
            return fallbackDiff(oldLines: oldLines, newLines: newLines)
        }

        let m = oldLines.count
        let n = newLines.count
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)

        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if oldLines[i] == newLines[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        var result: [DiffLine] = []
        var i = 0
        var j = 0
        while i < m || j < n {
            if i < m && j < n && oldLines[i] == newLines[j] {
                result.append(DiffLine(kind: .context, text: oldLines[i]))
                i += 1
                j += 1
            } else if j < n && (i == m || dp[i][j + 1] >= dp[i + 1][j]) {
                result.append(DiffLine(kind: .added, text: newLines[j]))
                j += 1
            } else {
                result.append(DiffLine(kind: .removed, text: oldLines[i]))
                i += 1
            }
        }
        return result
    }

    private static func fallbackDiff(oldLines: [String], newLines: [String]) -> [DiffLine] {
        var prefix = 0
        while prefix < oldLines.count && prefix < newLines.count && oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (oldLines.count - prefix) && suffix < (newLines.count - prefix)
            && oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
            suffix += 1
        }

        var result: [DiffLine] = []
        for line in oldLines.prefix(prefix) {
            result.append(DiffLine(kind: .context, text: line))
        }
        for line in oldLines[prefix..<(oldLines.count - suffix)] {
            result.append(DiffLine(kind: .removed, text: line))
        }
        for line in newLines[prefix..<(newLines.count - suffix)] {
            result.append(DiffLine(kind: .added, text: line))
        }
        for line in oldLines.suffix(suffix) {
            result.append(DiffLine(kind: .context, text: line))
        }
        return result
    }

    private static func trimContext(_ lines: [DiffLine], radius: Int) -> [DiffLine] {
        let changeIndices = lines.indices.filter { lines[$0].kind != .context }
        guard !changeIndices.isEmpty else { return [] }

        var keep = Array(repeating: false, count: lines.count)
        for index in changeIndices {
            let lower = max(0, index - radius)
            let upper = min(lines.count - 1, index + radius)
            for idx in lower...upper {
                keep[idx] = true
            }
        }
        return lines.indices.compactMap { keep[$0] ? lines[$0] : nil }
    }
}

struct ToolCardModel: Equatable, Identifiable {
    let id: String
    let name: String
    let target: String
    let arguments: String
    let output: String
    let result: [ContentBlock]?
    let status: ToolStepStatus
    let presentation: ToolStepPresentation
    let nestedCalls: [ToolCardModel]
    let nestedCallsTruncated: Bool

    init(
        id: String,
        name: String,
        target: String,
        arguments: String,
        output: String,
        result: [ContentBlock]?,
        status: ToolStepStatus,
        presentation: ToolStepPresentation,
        nestedCalls: [ToolCardModel] = [],
        nestedCallsTruncated: Bool = false
    ) {
        self.id = id
        self.name = name
        self.target = target
        self.arguments = arguments
        self.output = output
        self.result = result
        self.status = status
        self.presentation = presentation
        self.nestedCalls = nestedCalls
        self.nestedCallsTruncated = nestedCallsTruncated
    }
}

struct ToolStepCardView: View, Equatable {
    let card: ToolCardModel
    let reading: TranscriptReadingState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.displayScale) private var displayScale
    private var expanded: Bool { reading.isToolExpanded(card.id) }

    private var displayedBadge: String? {
        Self.stepBadgeText(for: card)
    }

    nonisolated static func stepBadgeText(for card: ToolCardModel) -> String? {
        if let badge = card.presentation.badge {
            return badge
        }
        guard !card.nestedCalls.isEmpty else {
            return nil
        }
        let count = card.nestedCalls.count
        return count == 1 ? "1 step" : "\(count) steps"
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.card == rhs.card && lhs.reading == rhs.reading
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                if reduceMotion {
                    reading.toggleTool(card.id)
                } else {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        reading.toggleTool(card.id)
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    statusIcon
                        .frame(width: 9, height: 9)
                        .accessibilityHidden(true)

                    Image(systemName: card.presentation.symbolName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(card.status == .failed ? RedEyeBrand.accent : .secondary)
                        .frame(width: 14)
                        .accessibilityHidden(true)

                    HStack(spacing: 6) {
                        Text(verbatim: card.presentation.verb)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                            .layoutPriority(1)

                        if !card.presentation.target.isEmpty {
                            Text(verbatim: card.presentation.target)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .truncationMode(.middle)
                        }
                    }
                    .lineLimit(1)

                    if let badge = displayedBadge {
                        ToolStepBadge(text: badge, detail: card.presentation.detail)
                    }

                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilitySummary)
            .accessibilityValue("\(card.status.rawValue), \(expanded ? "Expanded" : "Collapsed")")
            .help(tooltipText)

            if expanded {
                expandedDetail
            } else if card.status == .failed {
                let error = card.result.map(plainBlockText) ?? card.output
                if !error.isEmpty {
                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(RedEyeBrand.accent)
                        .lineLimit(3)
                        .modifier(ToolStepGuide(lineWidth: 1 / displayScale))
                }
            }
        }
    }

    private var accessibilitySummary: String {
        var parts = [card.presentation.verb]
        if !card.presentation.target.isEmpty {
            parts.append(card.presentation.target)
        }
        if let badge = displayedBadge {
            parts.append(badge)
        }
        return parts.joined(separator: " ")
    }

    private var tooltipText: String {
        if card.presentation.fullTarget.isEmpty {
            return card.status.rawValue
        }
        return "\(card.presentation.fullTarget) (\(card.status.rawValue))"
    }

    @ViewBuilder
    private var expandedDetail: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch card.presentation.detail {
            case let .read(path, lineRange):
                ToolPathHeader(path: path, suffix: lineRange)
                resultBlocksView(monospacedLanguage: CodeSyntaxHighlighter.languageForPath(path))

            case let .edit(path, edits, addedLines, removedLines):
                ToolPathHeader(
                    path: path,
                    suffix: addedLines > 0 || removedLines > 0 ? "+\(addedLines) −\(removedLines)" : nil
                )
                if !edits.isEmpty {
                    InlineDiffCardView(edits: edits)
                }
                if card.status == .failed || !hasOnlyEmptyOrSuccessEditResult {
                    resultBlocksView(monospacedLanguage: nil)
                }

            case let .write(path, lineCount, content, language):
                ToolPathHeader(path: path, suffix: lineCount == 1 ? "1 line" : "\(lineCount) lines")
                if !content.isEmpty {
                    CodePreviewCard(code: content, language: language)
                }
                if card.status == .failed {
                    resultBlocksView(monospacedLanguage: nil)
                }

            case let .bash(command):
                if !command.isEmpty {
                    ShellCommandHeaderCard(command: command)
                }
                resultBlocksView(monospacedLanguage: "")

            case let .search(pattern, scope, extraParameters):
                if (pattern != nil && !(pattern?.isEmpty ?? true)) || (scope != nil && !(scope?.isEmpty ?? true)) {
                    let items = searchSummaryParameters(pattern: pattern, scope: scope) + extraParameters
                    ParameterGridCard(parameters: items)
                } else if !extraParameters.isEmpty {
                    ParameterGridCard(parameters: extraParameters)
                }
                resultBlocksView(monospacedLanguage: "")

            case let .parameters(parameters):
                if !parameters.isEmpty {
                    ParameterGridCard(parameters: parameters)
                }
                resultBlocksView(monospacedLanguage: nil)

            case let .rawArguments(raw):
                if !raw.isEmpty {
                    Text(verbatim: raw)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                resultBlocksView(monospacedLanguage: nil)
            }

            if !card.nestedCalls.isEmpty || card.nestedCallsTruncated {
                nestedCallsSection
            }
        }
        .modifier(ToolStepGuide(lineWidth: 1 / displayScale))
    }

    @ViewBuilder
    private var nestedCallsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(card.nestedCalls) { nested in
                ToolStepCardView(card: nested, reading: reading)
                    .equatable()
            }
            if card.nestedCallsTruncated {
                Text("Some nested steps were omitted by Pi.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
    }

    private var hasOnlyEmptyOrSuccessEditResult: Bool {
        guard let result = card.result else {
            return card.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return card.status == .finished && result.allSatisfy { block in
            if case let .text(_, text) = block {
                return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || text.localizedStandardContains("Successfully replaced")
            }
            return false
        }
    }

    private func searchSummaryParameters(pattern: String?, scope: String?) -> [ToolParameter] {
        var result: [ToolParameter] = []
        if let pattern, !pattern.isEmpty {
            result.append(ToolParameter(key: "pattern", value: pattern))
        }
        if let scope, !scope.isEmpty {
            result.append(ToolParameter(key: "path", value: scope))
        }
        return result
    }

    @ViewBuilder
    private func resultBlocksView(monospacedLanguage: String?) -> some View {
        if let result = card.result, !result.isEmpty {
            ForEach(result) { block in
                switch block {
                case let .text(_, text):
                    if !text.isEmpty {
                        if let monospacedLanguage {
                            CodePreviewCard(code: text, language: monospacedLanguage)
                        } else {
                            MarkdownBlockView(text: text, isStreaming: false).equatable()
                        }
                    }
                case let .thinking(_, thinking):
                    Text(verbatim: thinking)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                case let .image(_, data, mimeType):
                    ToolImagePreview(data: data, mimeType: mimeType)
                case .toolCall:
                    EmptyView()
                }
            }
        } else if !card.output.isEmpty {
            if let monospacedLanguage {
                CodePreviewCard(code: card.output, language: monospacedLanguage)
            } else {
                Text(verbatim: card.output)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch card.status {
        case .requested:
            if differentiateWithoutColor {
                Circle().strokeBorder(.secondary.opacity(0.6), lineWidth: 1)
            } else {
                Circle().fill(.secondary.opacity(0.45)).frame(width: 6, height: 6)
            }
        case .active:
            if reduceMotion {
                Circle().strokeBorder(RedEyeBrand.working, lineWidth: 1.5).frame(width: 7, height: 7)
            } else {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .fixedSize()
                    .scaleEffect(0.55)
                    .tint(RedEyeBrand.working)
            }
        case .finished:
            if differentiateWithoutColor {
                Image(systemName: "checkmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(RedEyeBrand.working)
            } else {
                Circle().fill(RedEyeBrand.working).frame(width: 6, height: 6)
            }
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 8.5))
                .foregroundStyle(RedEyeBrand.accent)
        }
    }
}

private struct ToolStepBadge: View {
    let text: String
    let detail: ToolStepDetail

    var body: some View {
        if case let .edit(_, _, added, removed) = detail, (added > 0 || removed > 0) {
            HStack(spacing: 4) {
                if added > 0 {
                    Text("+\(added)")
                        .foregroundStyle(DiffPalette.addedText)
                }
                if removed > 0 {
                    Text("−\(removed)")
                        .foregroundStyle(DiffPalette.removedText)
                }
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RedEyeBrand.subtleSurface, in: Capsule())
        } else {
            Text(verbatim: text)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RedEyeBrand.subtleSurface, in: Capsule())
        }
    }
}

private struct ToolPathHeader: View {
    let path: String
    let suffix: String?

    var body: some View {
        if !path.isEmpty {
            HStack(spacing: 8) {
                Text(verbatim: path)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let suffix, !suffix.isEmpty {
                    Text(verbatim: suffix)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct InlineDiffCardView: View {
    let edits: [ToolEditChange]
    var body: some View {
        let hunks = InlineDiffBuilder.buildHunks(for: edits)
        if !hunks.isEmpty {
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(hunks.indices, id: \.self) { hunkIndex in
                        if hunkIndex > 0 {
                            Rectangle()
                                .fill(RedEyeBrand.hairline)
                                .frame(height: 1)
                                .padding(.vertical, 4)
                        }
                        ForEach(hunks[hunkIndex].lines.indices, id: \.self) { lineIndex in
                            diffLineRow(hunks[hunkIndex].lines[lineIndex])
                        }
                    }
                }
                .padding(.vertical, 4)
                .frame(minWidth: 420, alignment: .leading)
            }
            .background(RedEyeBrand.canvasSurface, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(RedEyeBrand.hairline, lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .textSelection(.enabled)
        }
    }

    private func diffLineRow(_ line: DiffLine) -> some View {
        HStack(spacing: 8) {
            Text(marker(for: line.kind))
                .foregroundStyle(markerColor(for: line.kind))
                .frame(width: 12, alignment: .center)
            Text(verbatim: line.text.isEmpty ? " " : line.text)
                .foregroundStyle(textColor(for: line.kind))
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.horizontal, 10)
        .padding(.vertical, 1.5)
        .background(backgroundColor(for: line.kind))
    }

    private func marker(for kind: DiffLine.Kind) -> String {
        switch kind {
        case .context: " "
        case .added: "+"
        case .removed: "−"
        }
    }

    private func markerColor(for kind: DiffLine.Kind) -> Color {
        switch kind {
        case .context: .secondary
        case .added: DiffPalette.addedText
        case .removed: DiffPalette.removedText
        }
    }

    private func textColor(for kind: DiffLine.Kind) -> Color {
        switch kind {
        case .context: .secondary
        case .added: .primary
        case .removed: .primary
        }
    }

    private func backgroundColor(for kind: DiffLine.Kind) -> Color {
        switch kind {
        case .context: .clear
        case .added: DiffPalette.addedBackground
        case .removed: DiffPalette.removedBackground
        }
    }
}

private struct ShellCommandHeaderCard: View {
    let command: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("$")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.tertiary)
            Text(verbatim: command)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                if reduceMotion {
                    copied = true
                } else {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        copied = true
                    }
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11))
                    .foregroundStyle(copied ? RedEyeBrand.working : .secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(copied ? "Copied command" : "Copy command")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RedEyeBrand.subtleSurface, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(RedEyeBrand.hairline, lineWidth: 1)
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled {
                copied = false
            }
        }
    }
}

private struct ParameterGridCard: View {
    let parameters: [ToolParameter]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
            ForEach(parameters.indices, id: \.self) { index in
                let parameter = parameters[index]
                GridRow {
                    Text(verbatim: parameter.key)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text(verbatim: parameter.value)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RedEyeBrand.subtleSurface, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(RedEyeBrand.hairline, lineWidth: 1)
        }
    }
}

private struct CodePreviewCard: View {
    private static let previewLineCap = 40

    let code: String
    let language: String
    @State private var showAllLines = false
    @State private var asyncHighlighted: AttributedString?

    private var lines: [String] {
        code.components(separatedBy: "\n")
    }

    private var displayedText: String {
        if showAllLines || lines.count <= Self.previewLineCap {
            return code
        }
        return lines.prefix(Self.previewLineCap).joined(separator: "\n")
    }

    private var highlighted: AttributedString {
        guard !language.isEmpty else { return AttributedString(displayedText) }
        if displayedText.utf8.count <= 16_384 {
            return CodeSyntaxHighlighter.highlight(displayedText, language: language)
        }
        return asyncHighlighted ?? AttributedString(displayedText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal) {
                Text(highlighted)
                    .font(.system(size: 12, design: .monospaced))
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .textSelection(.enabled)
            }
            if lines.count > Self.previewLineCap {
                Rectangle()
                    .fill(RedEyeBrand.hairline)
                    .frame(height: 1)
                Button {
                    showAllLines.toggle()
                } label: {
                    Text(showAllLines ? "Show fewer lines" : "Show all \(lines.count) lines")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
        }
        .background(RedEyeBrand.subtleSurface, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(RedEyeBrand.hairline, lineWidth: 1)
        }
        .task(id: displayedText) {
            guard !language.isEmpty,
                  displayedText.utf8.count > 16_384,
                  displayedText.utf8.count <= CodeSyntaxHighlighter.maxHighlightBytes else {
                asyncHighlighted = nil
                return
            }
            asyncHighlighted = CodeSyntaxHighlighter.highlight(displayedText, language: language)
        }
    }
}

private struct ToolImagePreview: View {
    let data: String
    let mimeType: String
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 480, maxHeight: 280)
                    .accessibilityLabel("Attached image")
            } else {
                Label("Image Preview Unavailable", systemImage: "photo")
            }
        }
        .task {
            guard ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(mimeType),
                  data.utf8.count <= 8 * 1024 * 1024,
                  let bytes = Data(base64Encoded: data),
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let identifier = CGImageSourceGetType(source) as String?,
                  let type = UTType(identifier), type.preferredMIMEType == mimeType else { return }
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 960
            ] as CFDictionary)
        }
    }
}

private struct ToolStepGuide: ViewModifier {
    let lineWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(.leading, 12)
            .padding(.bottom, 4)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(RedEyeBrand.hairline)
                    .frame(width: lineWidth)
            }
            .overlay(alignment: .bottomLeading) {
                Rectangle()
                    .fill(RedEyeBrand.hairline)
                    .frame(width: 7, height: lineWidth)
            }
            .padding(.leading, 4)
            .textSelection(.enabled)
    }
}

private enum DiffPalette {
    static let addedText = adaptive(light: 0x1A7F37, dark: 0x3FB950)
    static let removedText = adaptive(light: 0xCF222E, dark: 0xF85149)
    static let addedBackground = adaptive(light: 0x2DA44E, dark: 0x3FB950, lightOpacity: 0.11, darkOpacity: 0.14)
    static let removedBackground = adaptive(light: 0xCF222E, dark: 0xF85149, lightOpacity: 0.10, darkOpacity: 0.14)

    private static func adaptive(
        light: UInt32,
        dark: UInt32,
        lightOpacity: CGFloat = 1,
        darkOpacity: CGFloat = 1
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkOpacity : lightOpacity
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        })
    }
}

private func plainBlockText(_ blocks: [ContentBlock]) -> String {
    blocks.compactMap { block in
        switch block {
        case let .text(_, text), let .thinking(_, text): text
        case let .toolCall(_, _, name, arguments, _): "\(name) \(arguments)"
        case .image: nil
        }
    }.joined(separator: "\n")
}
