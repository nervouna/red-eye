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

        for line in source.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let opened = language {
                if trimmed == "```" {
                    result.append(.code(language: opened, text: code.joined(separator: "\n")))
                    language = nil
                    code.removeAll(keepingCapacity: true)
                } else {
                    code.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                flushAll()
                language = String(trimmed.dropFirst(3).prefix(40))
                continue
            }
            if trimmed.isEmpty {
                flushAll()
                continue
            }
            if isThematicBreak(trimmed) {
                flushAll()
                result.append(.thematicBreak)
                continue
            }
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                flushAll()
                result.append(.heading(level: hashes, text: String(trimmed.dropFirst(hashes + 1))))
                continue
            }
            if let quote = parseBlockquoteLine(trimmed) {
                flushParagraph()
                flushUnordered()
                flushOrdered()
                quoteLines.append(quote)
                continue
            }
            if let item = parseUnorderedListItem(trimmed) {
                flushParagraph()
                flushOrdered()
                flushQuote()
                unorderedItems.append(item)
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
                continue
            }
            flushUnordered()
            flushOrdered()
            flushQuote()
            paragraph.append(line)
        }

        flushAll()
        if let language {
            result.append(.code(language: language, text: code.joined(separator: "\n")))
        }
        return result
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
                    .lineSpacing(3)
                    .frame(maxWidth: 720, alignment: .leading)
            } else {
                FinalMarkdownView(text: text)
                    .id(text)
            }
        }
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
                    .lineSpacing(3)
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
                .lineSpacing(3)
                .frame(maxWidth: 720, alignment: .leading)
        case let .unorderedList(items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .foregroundStyle(.secondary)
                        InlineMarkdownView(text: items[index])
                            .lineSpacing(3)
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
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                        InlineMarkdownView(text: items[index])
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 8)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
        case let .blockquote(text):
            InlineMarkdownView(text: text)
                .lineSpacing(3)
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .padding(.vertical, 2)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.secondary.opacity(0.45))
                        .frame(width: 3)
                }
                .frame(maxWidth: 720, alignment: .leading)
        case .thematicBreak:
            Divider()
                .padding(.vertical, 4)
                .frame(maxWidth: 720, alignment: .leading)
        case let .code(language, text):
            MarkdownCodeBlockView(language: language, text: text)
                .frame(maxWidth: 800, alignment: .leading)
        }
    }
}

private struct MarkdownCodeBlockView: View {
    let language: String
    let text: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: language.isEmpty ? "Code" : language)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(copied ? Color.accentColor : Color.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider()

            ScrollView(.horizontal) {
                Text(verbatim: text)
                    .font(.system(.callout, design: .monospaced))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(10)
            }
        }
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.quaternary, lineWidth: 1)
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
