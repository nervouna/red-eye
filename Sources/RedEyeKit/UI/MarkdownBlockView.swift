import AppKit
import SwiftUI

struct MarkdownDocument {
    enum Block: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case code(language: String, text: String)
        case unorderedList([String])
        case orderedList(start: Int, items: [String])
        case blockquote(String)
        case table(headers: [String], rows: [[String]])
        case thematicBreak
    }

    static func blocks(_ source: String) -> [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        var unorderedItems: [String] = []
        var orderedStart: Int?
        var orderedItems: [String] = []
        var quoteLines: [String] = []
        var code: [String] = []
        var language: String?

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            result.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll(keepingCapacity: true)
        }

        func flushUnordered() {
            guard !unorderedItems.isEmpty else { return }
            result.append(.unorderedList(unorderedItems))
            unorderedItems.removeAll(keepingCapacity: true)
        }

        func flushOrdered() {
            guard !orderedItems.isEmpty else { return }
            result.append(.orderedList(start: orderedStart ?? 1, items: orderedItems))
            orderedItems.removeAll(keepingCapacity: true)
            orderedStart = nil
        }

        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            result.append(.blockquote(quoteLines.joined(separator: "\n")))
            quoteLines.removeAll(keepingCapacity: true)
        }

        func flushAll() {
            flushParagraph()
            flushUnordered()
            flushOrdered()
            flushQuote()
        }

        let lines = source.components(separatedBy: .newlines)
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let opened = language {
                if trimmed == "```" {
                    result.append(.code(language: opened, text: code.joined(separator: "\n")))
                    language = nil
                    code.removeAll(keepingCapacity: true)
                } else {
                    code.append(line)
                }
                index += 1
                continue
            }
            if trimmed.hasPrefix("```") {
                flushAll()
                language = String(trimmed.dropFirst(3).prefix(40))
                index += 1
                continue
            }
            if trimmed.isEmpty {
                flushAll()
                index += 1
                continue
            }
            if index + 1 < lines.count,
               !trimmed.hasPrefix(">"),
               !trimmed.hasPrefix("#"),
               let headers = parseTableHeader(trimmed, nextLine: lines[index + 1]) {
                flushAll()
                index += 2
                var rows: [[String]] = []
                while index < lines.count {
                    let rowLine = lines[index].trimmingCharacters(in: .whitespaces)
                    if rowLine.isEmpty || rowLine.hasPrefix("```") {
                        break
                    }
                    guard let cells = parseTableRow(rowLine) else {
                        break
                    }
                    rows.append(normalizeRow(cells, columnCount: headers.count))
                    index += 1
                }
                result.append(.table(headers: headers, rows: rows))
                continue
            }
            if isThematicBreak(trimmed) {
                flushAll()
                result.append(.thematicBreak)
                index += 1
                continue
            }
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                flushAll()
                result.append(.heading(level: hashes, text: String(trimmed.dropFirst(hashes + 1))))
                index += 1
                continue
            }
            if let quote = parseBlockquoteLine(trimmed) {
                flushParagraph()
                flushUnordered()
                flushOrdered()
                quoteLines.append(quote)
                index += 1
                continue
            }
            if let item = parseUnorderedListItem(trimmed) {
                flushParagraph()
                flushOrdered()
                flushQuote()
                unorderedItems.append(item)
                index += 1
                continue
            }
            if let (number, item) = parseOrderedListItem(trimmed) {
                flushParagraph()
                flushUnordered()
                flushQuote()
                if orderedStart == nil {
                    orderedStart = number
                }
                orderedItems.append(item)
                index += 1
                continue
            }
            flushUnordered()
            flushOrdered()
            flushQuote()
            paragraph.append(line)
            index += 1
        }

        flushAll()
        if let language {
            result.append(.code(language: language, text: code.joined(separator: "\n")))
        }
        return result
    }

    private static func parseTableHeader(_ headerLine: String, nextLine: String) -> [String]? {
        guard let headers = parseTableRow(headerLine),
              let separator = parseTableRow(nextLine.trimmingCharacters(in: .whitespaces)),
              headers.count == separator.count,
              isTableSeparator(separator) else {
            return nil
        }
        return headers
    }

    private static func parseTableRow(_ trimmedLine: String) -> [String]? {
        guard containsUnescapedPipe(trimmedLine) else { return nil }
        var body = trimmedLine
        if body.hasPrefix("|") {
            body.removeFirst()
        }
        if body.hasSuffix("|"), !isEscapedTrailingPipe(body) {
            body.removeLast()
        }

        var cells: [String] = []
        var current = ""
        var inInlineCode = false
        var index = body.startIndex

        while index < body.endIndex {
            let ch = body[index]
            if ch == "\\", !inInlineCode {
                let next = body.index(after: index)
                if next < body.endIndex, body[next] == "|" {
                    current.append("|")
                    index = body.index(after: next)
                    continue
                }
            }
            if ch == "`" {
                inInlineCode.toggle()
                current.append(ch)
                index = body.index(after: index)
                continue
            }
            if ch == "|", !inInlineCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current.removeAll(keepingCapacity: true)
                index = body.index(after: index)
                continue
            }
            current.append(ch)
            index = body.index(after: index)
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells.isEmpty ? nil : cells
    }

    private static func containsUnescapedPipe(_ line: String) -> Bool {
        var index = line.startIndex
        while index < line.endIndex {
            let ch = line[index]
            if ch == "\\" {
                let next = line.index(after: index)
                index = next < line.endIndex ? line.index(after: next) : line.endIndex
                continue
            }
            if ch == "|" {
                return true
            }
            index = line.index(after: index)
        }
        return false
    }

    private static func isEscapedTrailingPipe(_ bodyWithoutTrailingPipe: String) -> Bool {
        var backslashCount = 0
        var index = bodyWithoutTrailingPipe.endIndex
        while index > bodyWithoutTrailingPipe.startIndex {
            index = bodyWithoutTrailingPipe.index(before: index)
            if bodyWithoutTrailingPipe[index] == "\\" {
                backslashCount += 1
            } else {
                break
            }
        }
        return backslashCount % 2 == 1
    }

    private static func isTableSeparator(_ cells: [String]) -> Bool {
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { raw in
            var slice = raw[...]
            guard !slice.isEmpty else { return false }
            if slice.first == ":" { slice = slice.dropFirst() }
            if slice.last == ":" { slice = slice.dropLast() }
            return !slice.isEmpty && slice.allSatisfy { $0 == "-" }
        }
    }

    private static func normalizeRow(_ cells: [String], columnCount: Int) -> [String] {
        if cells.count == columnCount { return cells }
        if cells.count > columnCount { return Array(cells.prefix(columnCount)) }
        return cells + Array(repeating: "", count: columnCount - cells.count)
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { !$0.isWhitespace }
        guard compact.count >= 3, let marker = compact.first, marker == "-" || marker == "*" || marker == "_" else {
            return false
        }
        return compact.allSatisfy { $0 == marker }
    }

    private static func parseBlockquoteLine(_ trimmed: String) -> String? {
        guard trimmed.hasPrefix(">") else { return nil }
        let rest = trimmed.dropFirst()
        if rest.first == " " {
            return String(rest.dropFirst())
        }
        return String(rest)
    }

    private static func parseUnorderedListItem(_ trimmed: String) -> String? {
        for prefix in ["- ", "* ", "+ "] {
            if trimmed.hasPrefix(prefix) {
                return String(trimmed.dropFirst(prefix.count))
            }
        }
        return nil
    }

    private static func parseOrderedListItem(_ trimmed: String) -> (number: Int, text: String)? {
        let digits = trimmed.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9, let number = Int(digits) else { return nil }
        let afterDigits = trimmed.dropFirst(digits.count)
        guard afterDigits.hasPrefix(". ") else { return nil }
        return (number, String(afterDigits.dropFirst(2)))
    }

    static func inline(_ source: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: source, options: options) else {
            return AttributedString(source)
        }
        var result = AttributedString()
        for run in parsed.runs {
            var text = AttributedString(String(parsed[run.range].characters))
            text.inlinePresentationIntent = run.inlinePresentationIntent
            if let link = run.link, isSafeLink(link) { text.link = link }
            result += text
        }
        return result
    }

    static func isSafeLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        return url.host?.isEmpty == false
    }
}

struct MarkdownBlockView: View, Equatable {
    let text: String
    let isStreaming: Bool

    var body: some View {
        Group {
            if isStreaming {
                Text(verbatim: text)
                    .frame(maxWidth: 720, alignment: .leading)
            } else {
                FinalMarkdownView(text: text)
                    .id(text)
            }
        }
        .font(.system(size: 14))
        .lineSpacing(4)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            MarkdownDocument.isSafeLink(url) ? .systemAction : .discarded
        })
    }
}

private struct FinalMarkdownView: View {
    let text: String
    @State private var asyncBlocks: [MarkdownDocument.Block]?

    private var blocks: [MarkdownDocument.Block]? {
        if text.utf8.count <= 32_768 {
            return MarkdownDocument.blocks(text)
        }
        return asyncBlocks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let blocks {
                ForEach(blocks.indices, id: \.self) { index in
                    blockView(blocks[index])
                }
            } else {
                Text(verbatim: text)
                    .frame(maxWidth: 720, alignment: .leading)
            }
        }
        .task {
            if text.utf8.count > 32_768 {
                asyncBlocks = MarkdownDocument.blocks(text)
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownDocument.Block) -> some View {
        switch block {
        case let .heading(level, text):
            InlineMarkdownView(text: text)
                .font(level <= 2 ? .title3.weight(.semibold) : .headline)
                .padding(.top, level <= 2 ? 4 : 2)
                .frame(maxWidth: 720, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
        case let .paragraph(text):
            InlineMarkdownView(text: text)
                .frame(maxWidth: 720, alignment: .leading)
        case let .unorderedList(items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .foregroundStyle(.secondary)
                        InlineMarkdownView(text: items[index])
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 8)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
        case let .orderedList(start, items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items.indices, id: \.self) { index in
                    let (itemNumber, overflow) = start.addingReportingOverflow(index)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(overflow ? "\(start)+" : "\(itemNumber).")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        InlineMarkdownView(text: items[index])
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 8)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
        case let .blockquote(text):
            InlineMarkdownView(text: text)
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .padding(.vertical, 2)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(RedEyeBrand.accent.opacity(0.45))
                        .frame(width: 2.5)
                }
                .frame(maxWidth: 720, alignment: .leading)
        case let .table(headers, rows):
            MarkdownTableView(headers: headers, rows: rows)
                .frame(maxWidth: 760, alignment: .leading)
        case .thematicBreak:
            Divider()
                .padding(.vertical, 4)
                .frame(maxWidth: 720, alignment: .leading)
        case let .code(language, text):
            MarkdownCodeBlockView(language: language, text: text)
                .frame(maxWidth: 760, alignment: .leading)
        }
    }
}

private struct MarkdownTableView: View {
    let headers: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(headers.indices, id: \.self) { col in
                        InlineMarkdownView(text: headers[col])
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .background(RedEyeBrand.subtleSurface)

                ForEach(rows.indices, id: \.self) { rowIndex in
                    Rectangle()
                        .fill(RedEyeBrand.hairline)
                        .frame(height: 1)
                        .gridCellUnsizedAxes([.horizontal])
                    GridRow {
                        ForEach(rows[rowIndex].indices, id: \.self) { col in
                            InlineMarkdownView(text: rows[rowIndex][col])
                                .font(.system(size: 13))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .background(RedEyeBrand.canvasSurface, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(RedEyeBrand.hairline, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table, \(headers.count) columns, \(rows.count) rows")
    }
}

private struct MarkdownCodeBlockView: View {
    let language: String
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false
    @State private var asyncHighlighted: AttributedString?

    private var lineCount: Int {
        guard !text.isEmpty else { return 0 }
        return text.reduce(into: 1) { count, ch in
            if ch == "\n" { count += 1 }
        }
    }

    private var displayedCode: AttributedString {
        if text.utf8.count <= 16_384 {
            return CodeSyntaxHighlighter.highlight(text, language: language)
        }
        return asyncHighlighted ?? AttributedString(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: language.isEmpty ? "Code" : language.lowercased())
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if lineCount >= 6 {
                    Text("\(lineCount) lines")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    if reduceMotion {
                        copied = true
                    } else {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            copied = true
                        }
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(copied ? RedEyeBrand.working : .secondary)
                .accessibilityLabel(copied ? "Copied code" : "Copy code")
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)

            Rectangle()
                .fill(RedEyeBrand.hairline)
                .frame(height: 1)

            ScrollView(.horizontal) {
                Text(displayedCode)
                    .font(.system(size: 12.5, design: .monospaced))
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
            }
        }
        .background(RedEyeBrand.subtleSurface, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(RedEyeBrand.hairline, lineWidth: 1)
        }
        .task(id: text) {
            guard text.utf8.count > 16_384, text.utf8.count <= CodeSyntaxHighlighter.maxHighlightBytes else { return }
            asyncHighlighted = CodeSyntaxHighlighter.highlight(text, language: language)
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled {
                if reduceMotion {
                    copied = false
                } else {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        copied = false
                    }
                }
            }
        }
    }
}

private struct InlineMarkdownView: View {
    let text: String
    @State private var asyncRendered: AttributedString?

    private var rendered: AttributedString? {
        if text.utf8.count <= 4096 {
            return MarkdownDocument.inline(text)
        }
        return asyncRendered
    }

    var body: some View {
        Text(rendered ?? AttributedString(text))
            .task {
                if text.utf8.count > 4096 {
                    asyncRendered = MarkdownDocument.inline(text)
                }
            }
    }
}
