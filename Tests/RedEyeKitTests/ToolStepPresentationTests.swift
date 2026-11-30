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
                        details: nil,
                        nestedCalls: nil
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

    @Test func toolProjectionAttachesLiveNestedCallsInExecutionOrderAndNeverLeaksStandalone() throws {
        let assistantTurn1 = TimelineRow(
            id: .entry("a1"),
            entryId: "a1",
            content: .assistant(
                blocks: [
                    .toolCall(id: "b-cm", toolCallId: "cm-1", name: "codemode", argumentsText: "{\"code\":\"run()\"}", arguments: .object(["code": .string("run()")]))
                ],
                isStreaming: false,
                stopReason: "toolUse",
                errorMessage: nil
            )
        )
        let laterUser = TimelineRow(id: .entry("u2"), entryId: "u2", content: .user(blocks: [.text(id: "u2-0", text: "Thanks")]))
        let finalReply = TimelineRow(id: .entry("a2"), entryId: "a2", content: .assistant(blocks: [.text(id: "a2-0", text: "Done")], isStreaming: false, stopReason: "stop", errorMessage: nil))

        let tools: [String: ToolCallItem] = [
            "cm-1": ToolCallItem(toolCallId: "cm-1", toolName: "codemode", isActive: false, sequence: 0),
            "cm-1/10": ToolCallItem(
                toolCallId: "cm-1/10",
                parentToolCallId: "cm-1",
                toolName: "read",
                argsSummary: "{\"path\":\"tenth.swift\"}",
                output: "10",
                isActive: false,
                arguments: .object(["path": .string("tenth.swift")]),
                sequence: 10
            ),
            "cm-1/2": ToolCallItem(
                toolCallId: "cm-1/2",
                parentToolCallId: "cm-1",
                toolName: "read",
                argsSummary: "{\"path\":\"second.swift\"}",
                output: "2",
                isActive: false,
                arguments: .object(["path": .string("second.swift")]),
                sequence: 2
            ),
            "cm-1/2/sub": ToolCallItem(
                toolCallId: "cm-1/2/sub",
                parentToolCallId: "cm-1/2",
                toolName: "grep",
                argsSummary: "{\"pattern\":\"deep\"}",
                output: "hit",
                isActive: true,
                arguments: .object(["pattern": .string("deep")]),
                sequence: 3
            ),
            "orphan-nested": ToolCallItem(
                toolCallId: "orphan-nested",
                parentToolCallId: "missing-parent",
                toolName: "ls",
                isActive: false,
                sequence: 4
            ),
            "cycle-a": ToolCallItem(toolCallId: "cycle-a", parentToolCallId: "cycle-b", toolName: "read", sequence: 5),
            "cycle-b": ToolCallItem(toolCallId: "cycle-b", parentToolCallId: "cycle-a", toolName: "read", sequence: 6),
            "cycle-self": ToolCallItem(toolCallId: "cycle-self", parentToolCallId: "cycle-self", toolName: "read", sequence: 7)
        ]

        let projection = ToolProjection(rows: [assistantTurn1, laterUser, finalReply], tools: tools)
        #expect(projection.standalone.isEmpty)

        let cards = projection.cards(for: assistantTurn1)
        let parentCard = try #require(cards["b-cm"])
        #expect(parentCard.nestedCalls.map(\.id) == ["cm-1/2", "cm-1/2/sub", "cm-1/10"])
        #expect(parentCard.nestedCalls[1].status == .active)
        #expect(parentCard.nestedCallsTruncated == false)
    }

    @Test func toolProjectionAttachesPersistedNestedCallsAndMergesWithLiveWithoutDuplicates() throws {
        let assistantRow = TimelineRow(
            id: .entry("a1"),
            entryId: "a1",
            content: .assistant(
                blocks: [
                    .toolCall(id: "b-cm", toolCallId: "cm-1", name: "codemode", argumentsText: "{}", arguments: .object([:]))
                ],
                isStreaming: false,
                stopReason: "toolUse",
                errorMessage: nil
            )
        )
        let persistedNested = NestedToolCalls(
            calls: [
                NestedToolCallRecord(
                    id: "cm-1/1",
                    name: "read",
                    arguments: .object(["path": .string("a.swift")]),
                    argumentsText: "{\"path\":\"a.swift\"}",
                    status: .ok,
                    durationMs: 3
                ),
                NestedToolCallRecord(
                    id: "cm-1/2",
                    name: "bash",
                    arguments: nil,
                    argumentsText: "",
                    status: .error,
                    error: "exit 1"
                ),
                NestedToolCallRecord(
                    id: "cm-1/3",
                    name: "grep",
                    arguments: .object(["pattern": .string("x")]),
                    argumentsText: "{\"pattern\":\"x\"}",
                    status: .unfinished
                )
            ],
            complete: false
        )
        let resultRow = TimelineRow(
            id: .entry("r1"),
            entryId: "r1",
            content: .toolResult(
                toolCallId: "cm-1",
                toolName: "codemode",
                content: [.text(id: "r1-0", text: "ok")],
                isError: false,
                details: nil,
                nestedCalls: persistedNested
            )
        )

        let persistedOnly = ToolProjection(rows: [assistantRow, resultRow], tools: [:])
        let persistedCard = try #require(persistedOnly.cards(for: assistantRow)["b-cm"])
        #expect(persistedCard.nestedCalls.map(\.id) == ["cm-1/1", "cm-1/2", "cm-1/3"])
        #expect(persistedCard.nestedCalls.map(\.status) == [.finished, .failed, .requested])
        #expect(persistedCard.nestedCalls[1].output == "exit 1")
        #expect(persistedCard.nestedCallsTruncated == true)

        let liveTools: [String: ToolCallItem] = [
            "cm-1/1": ToolCallItem(
                toolCallId: "cm-1/1",
                parentToolCallId: "cm-1",
                toolName: "read",
                argsSummary: "{\"path\":\"a.swift\"}",
                output: "file text",
                isActive: false,
                sequence: 1
            ),
            "cm-1/3": ToolCallItem(
                toolCallId: "cm-1/3",
                parentToolCallId: "cm-1",
                toolName: "grep",
                argsSummary: "{\"pattern\":\"x\"}",
                output: "live match",
                isActive: true,
                arguments: .object(["pattern": .string("x")]),
                sequence: 2
            ),
            "cm-1/4": ToolCallItem(
                toolCallId: "cm-1/4",
                parentToolCallId: "cm-1",
                toolName: "write",
                argsSummary: "{\"path\":\"b.swift\"}",
                output: "",
                isActive: true,
                arguments: .object(["path": .string("b.swift")]),
                sequence: 3
            )
        ]

        let merged = ToolProjection(rows: [assistantRow, resultRow], tools: liveTools)
        let mergedCard = try #require(merged.cards(for: assistantRow)["b-cm"])
        #expect(mergedCard.nestedCalls.map(\.id) == ["cm-1/1", "cm-1/2", "cm-1/3", "cm-1/4"])
        #expect(mergedCard.nestedCalls[0].status == .finished)
        #expect(mergedCard.nestedCalls[1].status == .failed)
        #expect(mergedCard.nestedCalls[2].status == .active)
        #expect(mergedCard.nestedCalls[2].output == "live match")
        #expect(mergedCard.nestedCalls[3].status == .active)
        #expect(mergedCard.nestedCallsTruncated == true)
        #expect(merged.standalone.isEmpty)
    }

    @Test func toolProjectionSortsStandaloneByArrivalSequenceNotLexicographicalId() {
        let tools: [String: ToolCallItem] = [
            "call-2": ToolCallItem(toolCallId: "call-2", toolName: "read", isActive: true, sequence: 5),
            "call-10": ToolCallItem(toolCallId: "call-10", toolName: "bash", isActive: true, sequence: 1),
            "call-10/1": ToolCallItem(toolCallId: "call-10/1", parentToolCallId: "call-10", toolName: "grep", isActive: true, sequence: 2)
        ]
        let projection = ToolProjection(rows: [], tools: tools)
        #expect(projection.standalone.map(\.id) == ["call-10", "call-2"])
        #expect(projection.standalone[0].nestedCalls.map(\.id) == ["call-10/1"])
    }

    @Test func transcriptRowMatchesSearchesNestedToolCallNamesArgumentsAndErrors() {
        let assistantRow = TimelineRow(
            id: .entry("a1"),
            entryId: "a1",
            content: .assistant(
                blocks: [
                    .toolCall(id: "b-cm", toolCallId: "cm-1", name: "codemode", argumentsText: "{}", arguments: .object([:]))
                ],
                isStreaming: false,
                stopReason: "toolUse",
                errorMessage: nil
            )
        )
        let resultRow = TimelineRow(
            id: .entry("r1"),
            entryId: "r1",
            content: .toolResult(
                toolCallId: "cm-1",
                toolName: "codemode",
                content: [.text(id: "r1-0", text: "done")],
                isError: false,
                details: nil,
                nestedCalls: NestedToolCalls(
                    calls: [
                        NestedToolCallRecord(
                            id: "cm-1/1",
                            name: "custom_lookup",
                            arguments: .object(["query": .string("NeedleInHaystack")]),
                            argumentsText: "{\"query\":\"NeedleInHaystack\"}",
                            status: .error,
                            error: "NestedPermissionDenied"
                        )
                    ],
                    complete: true
                )
            )
        )
        let state = SessionState(
            tools: [
                "cm-1/2": ToolCallItem(
                    toolCallId: "cm-1/2",
                    parentToolCallId: "cm-1",
                    toolName: "live_nested_tool",
                    argsSummary: "{\"target\":\"LiveNestedArg\"}",
                    output: "LiveNestedOutput",
                    isActive: true,
                    sequence: 1
                )
            ],
            authoritativeRows: [assistantRow, resultRow]
        )
        let transcript = SessionTranscript(state)

        #expect(transcript.rowMatches(assistantRow, query: "custom_lookup"))
        #expect(transcript.rowMatches(assistantRow, query: "NeedleInHaystack"))
        #expect(transcript.rowMatches(assistantRow, query: "NestedPermissionDenied"))
        #expect(transcript.rowMatches(assistantRow, query: "live_nested_tool"))
        #expect(transcript.rowMatches(assistantRow, query: "LiveNestedArg"))
        #expect(transcript.rowMatches(assistantRow, query: "LiveNestedOutput"))
        #expect(!transcript.rowMatches(assistantRow, query: "UnrelatedSearchTerm"))
        #expect(transcript.matchCount(for: "NeedleInHaystack") == 1)
    }

    @Test func transcriptRowMatchesJoinedToolResultOutputAfterPruningTools() throws {
        var state = SessionState(
            tools: [
                "call-settled": ToolCallItem(
                    toolCallId: "call-settled",
                    toolName: "bash",
                    argsSummary: "{\"command\":\"echo hi\"}",
                    output: "UniqueStdoutTokenFromResult",
                    isActive: false,
                    sequence: 0
                )
            ]
        )
        let entries: [JSONValue] = [
            .object([
                "type": .string("message"),
                "id": .string("e1"),
                "parentId": .null,
                "message": .object([
                    "role": .string("assistant"),
                    "content": .array([
                        .object([
                            "type": .string("toolCall"),
                            "id": .string("call-settled"),
                            "name": .string("bash"),
                            "arguments": .object(["command": .string("echo hi")])
                        ])
                    ]),
                    "stopReason": .string("toolUse")
                ])
            ]),
            .object([
                "type": .string("message"),
                "id": .string("e2"),
                "parentId": .string("e1"),
                "message": .object([
                    "role": .string("toolResult"),
                    "toolCallId": .string("call-settled"),
                    "toolName": .string("bash"),
                    "content": .array([
                        .object(["type": .string("text"), "text": .string("UniqueStdoutTokenFromResult")])
                    ]),
                    "isError": .bool(false)
                ])
            ])
        ]
        let response = PiRPCResponse(
            success: true,
            data: .object([
                "entries": .array(entries),
                "leafId": .string("e2")
            ])
        )
        let result = try response.decodeEntries()
        let applied = SessionReconciler.applyEntriesResult(state: &state, result: result, wasIncremental: false)
        #expect(applied)
        #expect(state.tools.isEmpty)

        let transcript = SessionTranscript(state)
        let assistantRow = try #require(transcript.rows.first)
        #expect(transcript.rowMatches(assistantRow, query: "UniqueStdoutTokenFromResult"))
        #expect(transcript.matchCount(for: "UniqueStdoutTokenFromResult") == 1)
        #expect(!transcript.rowMatches(assistantRow, query: "MissingStdoutToken"))
        #expect(transcript.matchCount(for: "MissingStdoutToken") == 0)
    }

    @Test func toolProjectionResultCardPreservesEmptyToolCallIdResultAndNestedCalls() throws {
        let failedResultBlocks: [ContentBlock] = [.text(id: "r1", text: "Command failed with exit 2")]
        let failedRow = TimelineRow(
            id: .entry("r-failed"),
            entryId: "r-failed",
            content: .toolResult(
                toolCallId: "",
                toolName: "codemode",
                content: failedResultBlocks,
                isError: true,
                details: nil,
                nestedCalls: NestedToolCalls(
                    calls: [
                        NestedToolCallRecord(
                            id: "sub-1",
                            name: "read",
                            arguments: .object(["path": .string("Sources/App.swift")]),
                            argumentsText: "{\"path\":\"Sources/App.swift\"}",
                            status: .ok
                        ),
                        NestedToolCallRecord(
                            id: "sub-2",
                            name: "bash",
                            arguments: nil,
                            argumentsText: "{\"command\":\"ls\"}",
                            status: .error,
                            error: "boom"
                        )
                    ],
                    complete: false
                )
            )
        )
        let finishedResultBlocks: [ContentBlock] = [.text(id: "r2", text: "Finished output")]
        let finishedRow = TimelineRow(
            id: .entry("r-finished"),
            entryId: "r-finished",
            content: .toolResult(
                toolCallId: "",
                toolName: "bash",
                content: finishedResultBlocks,
                isError: false,
                details: nil,
                nestedCalls: nil
            )
        )

        let projection = ToolProjection(rows: [failedRow, finishedRow], tools: [:])
        #expect(!projection.isJoinedResult(failedRow))
        #expect(!projection.isJoinedResult(finishedRow))

        let failedCard = try #require(projection.resultCard(for: failedRow))
        #expect(failedCard.status == .failed)
        #expect(failedCard.result == failedResultBlocks)
        #expect(failedCard.nestedCalls.map(\.id) == ["sub-1", "sub-2"])
        #expect(failedCard.nestedCalls.map(\.status) == [.finished, .failed])
        try #require(failedCard.nestedCalls.count == 2)
        #expect(failedCard.nestedCalls[1].output == "boom")
        #expect(failedCard.nestedCallsTruncated == true)

        let finishedCard = try #require(projection.resultCard(for: finishedRow))
        #expect(finishedCard.status == .finished)
        #expect(finishedCard.result == finishedResultBlocks)
        #expect(finishedCard.nestedCalls.isEmpty)
        #expect(finishedCard.nestedCallsTruncated == false)
    }

    @Test func stepBadgeTextShowsCountOnlyWhenPresentationBadgeIsNil() {
        let cmPresentation = ToolStepPresentation.build(toolName: "codemode", arguments: .object([:]), argumentsText: "")
        let readPresentation = ToolStepPresentation.build(
            toolName: "read",
            arguments: .object(["path": .string("a.swift"), "limit": .number(5)]),
            argumentsText: ""
        )
        let nested = ToolCardModel(
            id: "cm/1",
            name: "read",
            target: readPresentation.target,
            arguments: "",
            output: "",
            result: nil,
            status: .finished,
            presentation: readPresentation
        )

        let emptyParent = ToolCardModel(
            id: "cm-0",
            name: "codemode",
            target: "",
            arguments: "",
            output: "",
            result: nil,
            status: .finished,
            presentation: cmPresentation
        )
        #expect(ToolStepCardView.stepBadgeText(for: emptyParent) == nil)

        let oneStepParent = ToolCardModel(
            id: "cm-1",
            name: "codemode",
            target: "",
            arguments: "",
            output: "",
            result: nil,
            status: .finished,
            presentation: cmPresentation,
            nestedCalls: [nested]
        )
        #expect(ToolStepCardView.stepBadgeText(for: oneStepParent) == "1 step")

        let twoStepsParent = ToolCardModel(
            id: "cm-2",
            name: "codemode",
            target: "",
            arguments: "",
            output: "",
            result: nil,
            status: .finished,
            presentation: cmPresentation,
            nestedCalls: [nested, nested]
        )
        #expect(ToolStepCardView.stepBadgeText(for: twoStepsParent) == "2 steps")

        let badgedParent = ToolCardModel(
            id: "read-1",
            name: "read",
            target: readPresentation.target,
            arguments: "",
            output: "",
            result: nil,
            status: .finished,
            presentation: readPresentation,
            nestedCalls: [nested, nested]
        )
        #expect(ToolStepCardView.stepBadgeText(for: badgedParent) == "L1–5")
    }
}
