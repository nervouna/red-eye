import Foundation
import Testing
@testable import RedEyeKit

struct ToolStepPresentationTests {
    @Test func mapsReadWithConcisePathAndLineRange() {
        let args = JSONValue.object([
            "path": .string("/Users/damao/Projects/red-eye/Sources/RedEyeKit/UI/TranscriptTimelineView.swift"),
            "offset": .number(10),
            "limit": .number(36)
        ])
        let presentation = ToolStepPresentation.build(toolName: "read", arguments: args, argumentsText: "")
        #expect(presentation.verb == "Read")
        #expect(presentation.symbolName == "doc.text")
        #expect(presentation.target == "UI/TranscriptTimelineView.swift")
        #expect(presentation.badge == "L10–45")
        #expect(presentation.detail == .read(
            path: "/Users/damao/Projects/red-eye/Sources/RedEyeKit/UI/TranscriptTimelineView.swift",
            lineRange: "L10–45"
        ))

        let offsetOnly = ToolStepPresentation.build(
            toolName: "read",
            arguments: .object(["file_path": .string("auth/retry.swift"), "offset": .number(12)]),
            argumentsText: ""
        )
        #expect(offsetOnly.target == "auth/retry.swift")
        #expect(offsetOnly.badge == "L12+")

        let limitOnly = ToolStepPresentation.build(
            toolName: "read",
            arguments: .object(["path": .string("README.md"), "limit": .number(50)]),
            argumentsText: ""
        )
        #expect(limitOnly.badge == "L1–50")
    }

    @Test func mapsEditWithSingleOldNewTextAndInlineDiff() {
        let oldText = """
            func greet() {
                print("hi")
                print("bye")
            }
            """
        let newText = """
            func greet() {
                print("hello")
                print("world")
                print("bye")
            }
            """
        let args = JSONValue.object([
            "path": .string("Sources/Greeter.swift"),
            "oldText": .string(oldText),
            "newText": .string(newText)
        ])
        let presentation = ToolStepPresentation.build(toolName: "edit", arguments: args, argumentsText: "")
        #expect(presentation.verb == "Edited")
        #expect(presentation.symbolName == "pencil.line")
        #expect(presentation.target == "Sources/Greeter.swift")
        #expect(presentation.badge == "+2 −1")

        guard case let .edit(_, edits, addedLines, removedLines) = presentation.detail else {
            Issue.record("Expected edit detail")
            return
        }
        #expect(edits == [ToolEditChange(oldText: oldText, newText: newText)])
        #expect(addedLines == 2)
        #expect(removedLines == 1)
        let hunks = InlineDiffBuilder.buildHunks(for: edits)
        #expect(hunks.count == 1)
        let lines = hunks[0].lines
        #expect(lines.contains(DiffLine(kind: .context, text: "func greet() {")))
        #expect(lines.contains(DiffLine(kind: .removed, text: "    print(\"hi\")")))
        #expect(lines.contains(DiffLine(kind: .added, text: "    print(\"hello\")")))
        #expect(lines.contains(DiffLine(kind: .added, text: "    print(\"world\")")))
        #expect(lines.contains(DiffLine(kind: .context, text: "    print(\"bye\")")))
    }

    @Test func mapsEditWithEditsArrayAcrossMultipleHunks() {
        let args = JSONValue.object([
            "path": .string("Package.swift"),
            "edits": .array([
                .object(["oldText": .string("let a = 1"), "newText": .string("let a = 2\nlet b = 3")]),
                .object(["oldText": .string("let c = 4"), "newText": .string("")])
            ])
        ])
        let presentation = ToolStepPresentation.build(toolName: "edit", arguments: args, argumentsText: "")
        #expect(presentation.badge == "+2 −2")
        guard case let .edit(_, edits, addedLines, removedLines) = presentation.detail else {
            Issue.record("Expected edit detail")
            return
        }
        #expect(edits == [
            ToolEditChange(oldText: "let a = 1", newText: "let a = 2\nlet b = 3"),
            ToolEditChange(oldText: "let c = 4", newText: "")
        ])
        #expect(addedLines == 2)
        #expect(removedLines == 2)
        let hunks = InlineDiffBuilder.buildHunks(for: edits)
        #expect(hunks.count == 2)
    }

    @Test func editBadgeUsesLinearPrefixSuffixSummaryWhileHunksDeferToLcsOnExpand() {
        let oldText = "A\nB\nC\nD"
        let newText = "A\nX\nC\nY\nD"
        let args = JSONValue.object([
            "path": .string("Sources/Example.swift"),
            "oldText": .string(oldText),
            "newText": .string(newText)
        ])

        let presentation = ToolStepPresentation.build(toolName: "edit", arguments: args, argumentsText: "")
        #expect(presentation.badge == "+3 −2")
        guard case let .edit(path, edits, addedLines, removedLines) = presentation.detail else {
            Issue.record("Expected edit detail")
            return
        }
        #expect(path == "Sources/Example.swift")
        #expect(addedLines == 3)
        #expect(removedLines == 2)
        #expect(edits == [ToolEditChange(oldText: oldText, newText: newText)])

        let hunks = InlineDiffBuilder.buildHunks(for: edits)
        #expect(hunks.count == 1)
        #expect(hunks[0].addedCount == 2)
        #expect(hunks[0].removedCount == 1)
        #expect(hunks[0].lines == [
            DiffLine(kind: .context, text: "A"),
            DiffLine(kind: .added, text: "X"),
            DiffLine(kind: .removed, text: "B"),
            DiffLine(kind: .context, text: "C"),
            DiffLine(kind: .added, text: "Y"),
            DiffLine(kind: .context, text: "D")
        ])
    }

    @Test func editSummaryHandlesLargeInputsLinearly() {
        let sharedPrefix = (0..<1_500).map { "line \($0)" }
        let sharedSuffix = (1_500..<3_000).map { "line \($0)" }
        let oldText = (sharedPrefix + ["old middle"] + sharedSuffix).joined(separator: "\n")
        let newText = (sharedPrefix + ["new middle 1", "new middle 2"] + sharedSuffix).joined(separator: "\n")
        let args = JSONValue.object([
            "path": .string("Sources/Large.swift"),
            "oldText": .string(oldText),
            "newText": .string(newText)
        ])

        let presentation = ToolStepPresentation.build(toolName: "edit", arguments: args, argumentsText: "")
        #expect(presentation.badge == "+2 −1")
        guard case let .edit(_, edits, addedLines, removedLines) = presentation.detail else {
            Issue.record("Expected edit detail")
            return
        }
        #expect(edits.count == 1)
        #expect(addedLines == 2)
        #expect(removedLines == 1)
    }

    @Test func transcriptMatchCountMatchesRawToolFieldsWithoutBuildingPresentations() {
        let state = SessionState(
            tools: [
                "call-live": ToolCallItem(
                    toolCallId: "call-live",
                    toolName: "bash",
                    argsSummary: "{\"command\":\"swift test\"}",
                    output: "live stdout marker"
                )
            ],
            authoritativeRows: [
                TimelineRow(
                    id: .entry("user-1"),
                    content: .user(blocks: [.text(id: "u1", text: "Please update App.swift")])
                ),
                TimelineRow(
                    id: .entry("assistant-edit"),
                    content: .assistant(
                        blocks: [
                            .toolCall(
                                id: "tc-edit",
                                toolCallId: "call-edit",
                                name: "edit",
                                argumentsText: "{\"path\":\"Sources/App.swift\",\"oldText\":\"a\",\"newText\":\"b\"}",
                                arguments: nil
                            )
                        ],
                        isStreaming: false,
                        stopReason: "toolUse",
                        errorMessage: nil
                    )
                ),
                TimelineRow(
                    id: .entry("result-edit"),
                    content: .toolResult(
                        toolCallId: "call-edit",
                        toolName: "edit",
                        content: [.text(id: "r1", text: "App.swift updated")],
                        isError: false,
                        details: nil
                    )
                ),
                TimelineRow(
                    id: .entry("assistant-live"),
                    content: .assistant(
                        blocks: [
                            .toolCall(
                                id: "tc-live",
                                toolCallId: "call-live",
                                name: "",
                                argumentsText: "",
                                arguments: nil
                            )
                        ],
                        isStreaming: true,
                        stopReason: nil,
                        errorMessage: nil
                    )
                )
            ]
        )

        let transcript = SessionTranscript(state)
        #expect(transcript.matchCount(for: "App.swift") == 2)
        #expect(transcript.matchCount(for: "edit") == 1)
        #expect(transcript.matchCount(for: "Edited") == 0)
        #expect(transcript.matchCount(for: "bash") == 1)
        #expect(transcript.matchCount(for: "swift test") == 1)
        #expect(transcript.matchCount(for: "live stdout marker") == 1)
        #expect(transcript.matchCount(for: "Ran") == 0)
    }

    @Test func mapsWriteWithLineCountAndLanguage() {
        let content = "struct Config {\n    let port = 8080\n}\n"
        let args = JSONValue.object([
            "path": .string("Sources/Config.swift"),
            "content": .string(content)
        ])
        let presentation = ToolStepPresentation.build(toolName: "write", arguments: args, argumentsText: "")
        #expect(presentation.verb == "Wrote")
        #expect(presentation.symbolName == "doc.badge.plus")
        #expect(presentation.target == "Sources/Config.swift")
        #expect(presentation.badge == "3 lines")
        #expect(presentation.detail == .write(
            path: "Sources/Config.swift",
            lineCount: 3,
            content: content,
            language: "swift"
        ))
    }

    @Test func mapsBashWithConciseCommandAndStructuredDetail() {
        let raw = #"{"command":"swift test --filter MarkdownRendererTests\necho done","timeout":30}"#
        let presentation = ToolStepPresentation.build(toolName: "bash", arguments: nil, argumentsText: raw)
        #expect(presentation.verb == "Ran")
        #expect(presentation.symbolName == "terminal")
        #expect(presentation.target == "swift test --filter MarkdownRendererTests")
        #expect(presentation.detail == .bash(command: "swift test --filter MarkdownRendererTests\necho done"))
    }

    @Test func mapsGrepFindAndLsTools() {
        let grep = ToolStepPresentation.build(
            toolName: "grep",
            arguments: .object(["pattern": .string("ToolProjection"), "path": .string("Sources/RedEyeKit")]),
            argumentsText: ""
        )
        #expect(grep.verb == "Searched")
        #expect(grep.symbolName == "magnifyingglass")
        #expect(grep.target == "ToolProjection in Sources/RedEyeKit")

        let find = ToolStepPresentation.build(
            toolName: "find",
            arguments: .object(["pattern": .string("*.swift"), "path": .string("Tests")]),
            argumentsText: ""
        )
        #expect(find.verb == "Found")
        #expect(find.symbolName == "doc.text.magnifyingglass")
        #expect(find.target == "*.swift in Tests")

        let ls = ToolStepPresentation.build(
            toolName: "ls",
            arguments: .object(["path": .string("Sources/RedEyeKit/UI")]),
            argumentsText: ""
        )
        #expect(ls.verb == "Listed")
        #expect(ls.symbolName == "folder")
        #expect(ls.target == "RedEyeKit/UI")
    }

    @Test func humanizesMcpAndUnknownToolsWithKeyValueParameters() {
        let mcp = ToolStepPresentation.build(
            toolName: "mcp__affogato__generate_image",
            arguments: .object([
                "prompt": .string("Minimalist macOS app icon"),
                "steps": .number(24),
                "transparent": .bool(false)
            ]),
            argumentsText: ""
        )
        #expect(mcp.verb == "Affogato: Generate Image")
        #expect(mcp.symbolName == "puzzlepiece.extension")
        #expect(mcp.detail == .parameters([
            ToolParameter(key: "prompt", value: "Minimalist macOS app icon"),
            ToolParameter(key: "steps", value: "24"),
            ToolParameter(key: "transparent", value: "false")
        ]))

        let custom = ToolStepPresentation.build(
            toolName: "fetch-web_page",
            arguments: .object(["url": .string("https://example.com")]),
            argumentsText: ""
        )
        #expect(custom.verb == "Fetch Web Page")
        #expect(custom.target == "https://example.com")
        #expect(custom.detail == .parameters([ToolParameter(key: "url", value: "https://example.com")]))
    }

    @Test func handlesPartialStreamingArgumentsGracefully() {
        let partial = ToolStepPresentation.build(
            toolName: "edit",
            arguments: nil,
            argumentsText: "{\"path\":\"Sources/App.swift\",\"oldText\":\"abc"
        )
        #expect(partial.verb == "Edited")
        #expect(partial.detail == .rawArguments("{\"path\":\"Sources/App.swift\",\"oldText\":\"abc"))
    }
}
