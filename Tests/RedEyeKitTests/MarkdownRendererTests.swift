import Foundation
import Testing
@testable import RedEyeKit

struct MarkdownRendererTests {
    @Test func parsesNativeBlocksAndInlineFormatting() throws {
        let blocks = MarkdownDocument.blocks("""
            ## Setup
            **bold** *italic* `inline` [docs](https://example.com)

            ```swift
            let value = 1
            ```
            """)
        #expect(blocks.count == 3)
        #expect(blocks.first == .heading(level: 2, text: "Setup"))
        #expect(blocks.last == .code(language: "swift", text: "let value = 1"))
        let inline = MarkdownDocument.inline("**bold** *italic* `inline` [docs](https://example.com)")
        #expect(inline.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        #expect(inline.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
        #expect(inline.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
        #expect(inline.runs.compactMap(\.link) == [URL(string: "https://example.com")])
    }

    @Test func untrustedMarkupCannotCreateLinksOrImages() {
        let source = "[unsafe](javascript:alert) <img src=\"https://example.com/pixel\"> ![image](https://example.com/pixel)"
        let inline = MarkdownDocument.inline(source)
        #expect(inline.runs.allSatisfy { $0.link == nil })
        #expect(String(inline.characters).contains("<img src="))
    }

    @Test func parsesListsBlockquotesThematicBreaksHeadingsAndCode() {
        let source = """
            # Title

            Intro paragraph.

            - First bullet
            * Second bullet
            + Third bullet

            1. Step one
            2. Step two

            > Quoted line one
            > Quoted line two

            ---

            ***

            ___

            ```ts
            const x = 1
            ```
            """
        let blocks = MarkdownDocument.blocks(source)
        #expect(blocks == [
            .heading(level: 1, text: "Title"),
            .paragraph("Intro paragraph."),
            .unorderedList(["First bullet", "Second bullet", "Third bullet"]),
            .orderedList(start: 1, items: ["Step one", "Step two"]),
            .blockquote("Quoted line one\nQuoted line two"),
            .thematicBreak,
            .thematicBreak,
            .thematicBreak,
            .code(language: "ts", text: "const x = 1")
        ])
    }

    @Test func parsesOrderedListStartingAboveOne() {
        let blocks = MarkdownDocument.blocks("""
            4. Resume at step four
            5. Finish
            """)
        #expect(blocks == [
            .orderedList(start: 4, items: ["Resume at step four", "Finish"])
        ])
    }

    @Test func treatsOversizedOrderedListMarkerAsParagraph() {
        let blocks = MarkdownDocument.blocks("9223372036854775807. First")
        #expect(blocks == [
            .paragraph("9223372036854775807. First")
        ])
    }
}
