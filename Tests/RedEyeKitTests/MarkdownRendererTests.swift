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

    @Test func parsesPipeTablesWithAlignmentsInlineCodeAndEscapes() {
        let source = """
            Summary:

            | Tool | Status | Notes |
            | :--- | :---: | ---: |
            | `a | b` | Pass | Escaped \\| pipe |
            | edit | Pass |
            """
        let blocks = MarkdownDocument.blocks(source)
        #expect(blocks == [
            .paragraph("Summary:"),
            .table(
                headers: ["Tool", "Status", "Notes"],
                rows: [
                    ["`a | b`", "Pass", "Escaped | pipe"],
                    ["edit", "Pass", ""]
                ]
            )
        ])
    }

    @Test func parsesPipeTableWithoutOuterPipesAndHeaderOnlyTable() {
        let source = """
            Key | Value
            --- | ---
            one | 1

            | Only | Header |
            | --- | --- |
            """
        let blocks = MarkdownDocument.blocks(source)
        #expect(blocks == [
            .table(headers: ["Key", "Value"], rows: [["one", "1"]]),
            .table(headers: ["Only", "Header"], rows: [])
        ])
    }

    @Test func preservesEscapedTrailingPipeWithoutOuterPipesAndStripsOuterPipeAfterEscapedBackslash() {
        let escapedPipeSource = """
            A | B
            --- | ---
            x | y\\|
            """
        let escapedPipeBlocks = MarkdownDocument.blocks(escapedPipeSource)
        #expect(escapedPipeBlocks == [
            .table(headers: ["A", "B"], rows: [["x", "y|"]])
        ])

        let escapedBackslashSource = """
            A | B
            --- | ---
            x | y\\\\|
            """
        let escapedBackslashBlocks = MarkdownDocument.blocks(escapedBackslashSource)
        #expect(escapedBackslashBlocks == [
            .table(headers: ["A", "B"], rows: [["x", "y\\\\"]])
        ])
    }

    @Test func rejectsMismatchedTableSeparatorAsParagraph() {
        let source = """
            | A | B |
            | --- |
            | 1 | 2 |
            """
        let blocks = MarkdownDocument.blocks(source)
        #expect(blocks == [
            .paragraph("| A | B |\n| --- |\n| 1 | 2 |")
        ])
    }

    @Test(arguments: [
        "swift", "ts", "typescript", "js", "javascript",
        "python", "py", "bash", "sh", "zsh",
        "json", "rust", "rs", "go", "yaml", "yml", "diff", "patch"
    ])
    func syntaxHighlighterSupportsAllSpecifiedLanguages(language: String) {
        #expect(CodeSyntaxHighlighter.isSupported(language))
    }

    @Test func syntaxHighlighterTokenizesSwiftPythonJsonAndDiff() {
        let swiftCode = """
            // Greeting
            struct User {
                let count: Int = 42
                func name() -> String { "Ada" }
            }
            """
        let swiftTokens = CodeSyntaxHighlighter.tokenize(swiftCode, language: "swift")
        #expect(swiftTokens.contains { $0.kind == .comment && String(swiftCode[$0.range]).contains("Greeting") })
        #expect(swiftTokens.contains { $0.kind == .keyword && String(swiftCode[$0.range]) == "struct" })
        #expect(swiftTokens.contains { $0.kind == .type && String(swiftCode[$0.range]) == "User" })
        #expect(swiftTokens.contains { $0.kind == .number && String(swiftCode[$0.range]) == "42" })
        #expect(swiftTokens.contains { $0.kind == .string && String(swiftCode[$0.range]) == "\"Ada\"" })

        let highlightedSwift = CodeSyntaxHighlighter.highlight(swiftCode, language: "swift")
        #expect(String(highlightedSwift.characters) == swiftCode)
        #expect(highlightedSwift.runs.contains { $0.foregroundColor != nil })

        let pyCode = "# note\ndef greet(n):\n    return True"
        let pyTokens = CodeSyntaxHighlighter.tokenize(pyCode, language: "py")
        #expect(pyTokens.contains { $0.kind == .comment })
        #expect(pyTokens.contains { $0.kind == .keyword && String(pyCode[$0.range]) == "def" })
        #expect(pyTokens.contains { $0.kind == .keyword && String(pyCode[$0.range]) == "True" })

        let jsonCode = "{\"enabled\": true, \"count\": 3}"
        let jsonTokens = CodeSyntaxHighlighter.tokenize(jsonCode, language: "json")
        #expect(jsonTokens.contains { $0.kind == .keyword && String(jsonCode[$0.range]) == "true" })
        #expect(jsonTokens.contains { $0.kind == .number && String(jsonCode[$0.range]) == "3" })

        let diffCode = "@@ -1,2 +1,2 @@\n-old\n+new"
        let diffTokens = CodeSyntaxHighlighter.tokenize(diffCode, language: "diff")
        #expect(diffTokens.contains { $0.kind == .diffHeader })
        #expect(diffTokens.contains { $0.kind == .diffRemoved })
        #expect(diffTokens.contains { $0.kind == .diffAdded })
    }

    @Test func syntaxHighlighterTokenizesBashRustGoTypeScriptAndYaml() {
        let tsCode = "const total: number = 10; // items"
        #expect(CodeSyntaxHighlighter.tokenize(tsCode, language: "ts").contains { $0.kind == .keyword && String(tsCode[$0.range]) == "const" })

        let bashCode = "if [ -f \"$HOME/app\" ]; then echo 1; fi"
        #expect(CodeSyntaxHighlighter.tokenize(bashCode, language: "zsh").contains { $0.kind == .keyword && String(bashCode[$0.range]) == "if" })

        let rustCode = "pub fn run(count: usize) -> bool { true }"
        #expect(CodeSyntaxHighlighter.tokenize(rustCode, language: "rs").contains { $0.kind == .keyword && String(rustCode[$0.range]) == "fn" })

        let goCode = "package main\nfunc main() { return }"
        #expect(CodeSyntaxHighlighter.tokenize(goCode, language: "go").contains { $0.kind == .keyword && String(goCode[$0.range]) == "package" })

        let yamlCode = "name: red-eye\nenabled: true # active"
        let yamlTokens = CodeSyntaxHighlighter.tokenize(yamlCode, language: "yml")
        #expect(yamlTokens.contains { $0.kind == .comment })
        #expect(yamlTokens.contains { $0.kind == .keyword && String(yamlCode[$0.range]) == "true" })
    }

    @Test func syntaxHighlighterFallsBackToPlainTextAboveSafetyCapAndForUnknownLanguages() {
        let oversized = String(repeating: "let x = 1\n", count: 7_000)
        #expect(oversized.utf8.count > CodeSyntaxHighlighter.maxHighlightBytes)
        #expect(CodeSyntaxHighlighter.tokenize(oversized, language: "swift").isEmpty)

        let plain = CodeSyntaxHighlighter.highlight(oversized, language: "swift")
        #expect(String(plain.characters) == oversized)
        #expect(plain.runs.allSatisfy { $0.foregroundColor == nil })

        let unknown = CodeSyntaxHighlighter.highlight("let x = 1", language: "brainfuck")
        #expect(String(unknown.characters) == "let x = 1")
        #expect(unknown.runs.allSatisfy { $0.foregroundColor == nil })
    }

    @Test func syntaxHighlighterMapsCommonFilePathsToLanguages() {
        #expect(CodeSyntaxHighlighter.languageForPath("Sources/App.swift") == "swift")
        #expect(CodeSyntaxHighlighter.languageForPath("web/index.ts") == "ts")
        #expect(CodeSyntaxHighlighter.languageForPath("scripts/lint.py") == "python")
        #expect(CodeSyntaxHighlighter.languageForPath("scripts/build.sh") == "bash")
        #expect(CodeSyntaxHighlighter.languageForPath("Package.json") == "json")
        #expect(CodeSyntaxHighlighter.languageForPath("main.rs") == "rust")
        #expect(CodeSyntaxHighlighter.languageForPath("cmd/server.go") == "go")
        #expect(CodeSyntaxHighlighter.languageForPath(".github/ci.yml") == "yaml")
        #expect(CodeSyntaxHighlighter.languageForPath("changes.patch") == "diff")
        #expect(CodeSyntaxHighlighter.languageForPath("notes.txt") == "")
    }
}
