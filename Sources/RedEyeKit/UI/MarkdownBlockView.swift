import AppKit
import SwiftUI

struct MarkdownDocument {
    enum Block: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case code(language: String, text: String)
    }

    static func blocks(_ source: String) -> [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        var code: [String] = []
        var language: String?
        func flushParagraph() {
            if !paragraph.isEmpty {
                result.append(.paragraph(paragraph.joined(separator: "\n")))
                paragraph.removeAll(keepingCapacity: true)
            }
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
                flushParagraph()
                language = String(trimmed.dropFirst(3).prefix(40))
                continue
            }
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                flushParagraph()
                result.append(.heading(level: hashes, text: String(trimmed.dropFirst(hashes + 1))))
            } else if trimmed.isEmpty {
                flushParagraph()
            } else {
                paragraph.append(line)
            }
        }
        flushParagraph()
        if let language {
            result.append(.code(language: language, text: code.joined(separator: "\n")))
        }
        return result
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
    @State private var blocks: [MarkdownDocument.Block]?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let blocks {
                ForEach(blocks.indices, id: \.self) { index in
                    switch blocks[index] {
                    case let .heading(level, text):
                        InlineMarkdownView(text: text)
                            .font(level <= 2 ? .title2 : .headline)
                            .accessibilityAddTraits(.isHeader)
                    case let .paragraph(text):
                        InlineMarkdownView(text: text)
                    case let .code(language, text):
                        codeBlock(language: language, text: text)
                    }
                }
            } else {
                Text(verbatim: text)
            }
        }
        .task { blocks = MarkdownDocument.blocks(text) }
    }

    private func codeBlock(language: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: language.isEmpty ? "Code" : language)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .buttonStyle(.borderless)
            }
            ScrollView(.horizontal) {
                Text(verbatim: text)
                    .font(.system(.body, design: .monospaced))
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct InlineMarkdownView: View {
    let text: String
    @State private var rendered: AttributedString?

    var body: some View {
        Text(rendered ?? AttributedString(text))
            .task { rendered = MarkdownDocument.inline(text) }
    }
}
