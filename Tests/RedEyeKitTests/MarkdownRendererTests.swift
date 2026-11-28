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
}
