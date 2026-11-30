import Foundation
import RedEyeKit
import Testing

@Suite("SessionReconciler Tests")
struct SessionReconcilerTests {
    private func makeMessageEntry(
        id: String,
        parentId: String?,
        role: String,
        text: String
    ) -> JSONValue {
        .object([
            "type": .string("message"),
            "id": .string(id),
            "parentId": parentId.map(JSONValue.string) ?? .null,
            "message": .object([
                "role": .string(role),
                "content": .array([
                    .object(["type": .string("text"), "text": .string(text)])
                ])
            ])
        ])
    }

    @Test("Walks parentId from leafId ignoring abandoned sibling branches and preserving metadata chain")
    func walksActiveBranchIgnoringSiblings() {
        var state = SessionState(
            handle: SessionHandle(),
            generation: WorkerGeneration(rawValue: 1),
            sessionId: "sess-1",
            workerPhase: .ready
        )

        let entries: [JSONValue] = [
            makeMessageEntry(id: "e1", parentId: nil, role: "user", text: "Root prompt"),
            .object([
                "type": .string("model_change"),
                "id": .string("e2"),
                "parentId": .string("e1"),
                "provider": .string("anthropic"),
                "modelId": .string("claude-sonnet-4-5")
            ]),
            makeMessageEntry(id: "e3-abandoned", parentId: "e2", role: "assistant", text: "Old branch"),
            makeMessageEntry(id: "e4-active", parentId: "e2", role: "assistant", text: "Active branch"),
            .object([
                "type": .string("thinking_level_change"),
                "id": .string("e5"),
                "parentId": .string("e4-active"),
                "thinkingLevel": .string("high")
            ]),
            makeMessageEntry(id: "e6-leaf", parentId: "e5", role: "user", text: "Follow up")
        ]

        let response = PiRPCResponse(
            id: "ge-1",
            command: "get_entries",
            success: true,
            data: .object([
                "entries": .array(entries),
                "leafId": .string("e6-leaf")
            ])
        )

        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(
                generation: state.generation,
                command: .getEntries(since: nil),
                commandId: "ge-1",
                response: response
            )
        )

        #expect(state.activeLeafId == "e6-leaf")
        #expect(state.lastAppendedEntryId == "e6-leaf")
        #expect(state.timelineRows.count == 3)
        #expect(state.timelineRows.map(\.id) == [.entry("e1"), .entry("e4-active"), .entry("e6-leaf")])
    }

    @Test("An authoritative nil leaf clears the active branch", arguments: [false, true])
    func nilLeafClearsActiveBranch(wasIncremental: Bool) throws {
        let entries = ["e1": makeMessageEntry(id: "e1", parentId: nil, role: "user", text: "Old branch")]
        var state = SessionState(
            entriesById: entries,
            authoritativeRows: SessionReconciler.projectActiveBranch(entriesById: entries, leafId: "e1"),
            lastAppendedEntryId: "e1",
            activeLeafId: "e1"
        )
        let response = PiRPCResponse(
            success: true,
            data: .object(["entries": .array([]), "leafId": .null])
        )
        let result = try response.decodeEntries()

        let applied = SessionReconciler.applyEntriesResult(
            state: &state,
            result: result,
            wasIncremental: wasIncremental
        )

        #expect(applied)
        #expect(state.activeLeafId == nil)
        #expect(state.authoritativeRows.isEmpty)
    }

    @Test("Incremental since uses lastAppendedEntryId and replaces streaming overlay with zero duplicates")
    func incrementalSinceReplacesStreamingOverlay() throws {
        let gen = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready
        )

        let initialEntries: [JSONValue] = [
            makeMessageEntry(id: "e1", parentId: nil, role: "user", text: "Hello"),
            makeMessageEntry(id: "e2-sibling", parentId: "e1", role: "assistant", text: "Sibling")
        ]
        let initialResponse = PiRPCResponse(
            id: "ge-1",
            command: "get_entries",
            success: true,
            data: .object([
                "entries": .array(initialEntries),
                "leafId": .string("e1")
            ])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: gen, command: .getEntries(since: nil), commandId: "ge-1", response: initialResponse)
        )

        #expect(state.activeLeafId == "e1")
        #expect(state.lastAppendedEntryId == "e2-sibling")

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .messageStart(message: .object(["role": .string("assistant")])))
        )
        let updatePayload: JSONValue = .object([
            "type": .string("message_update"),
            "assistantMessageEvent": .object([
                "type": .string("text_delta"),
                "contentIndex": .number(0),
                "delta": .string("Streamed reply")
            ])
        ])
        let decoded = try PiRPCInboundRecord.decode(data: JSONEncoder().encode(updatePayload))
        guard case let .event(updateEvent) = decoded else {
            Issue.record("Expected event")
            return
        }
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: updateEvent)
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .messageEnd(message: .object([
                    "role": .string("assistant"),
                    "content": .array([.object(["type": .string("text"), "text": .string("Streamed reply")])])
                ]))
            )
        )
        #expect(state.timelineRows.count == 2)

        let settledEffects = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .agentSettled(aborted: false))
        )
        #expect(settledEffects.contains(.reconcileEntries(generation: gen, sinceEntryId: "e2-sibling")))

        let incrementalEntries: [JSONValue] = [
            makeMessageEntry(id: "e3", parentId: "e1", role: "assistant", text: "Streamed reply")
        ]
        let incrementalResponse = PiRPCResponse(
            id: "ge-2",
            command: "get_entries",
            success: true,
            data: .object([
                "entries": .array(incrementalEntries),
                "leafId": .string("e3")
            ])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: gen, command: .getEntries(since: "e2-sibling"), commandId: "ge-2", response: incrementalResponse)
        )

        #expect(state.activeLeafId == "e3")
        #expect(state.lastAppendedEntryId == "e3")
        #expect(state.timelineRows.count == 2)
        #expect(state.timelineRows.map(\.id) == [.entry("e1"), .entry("e3")])
    }

    @Test("Invalid since cursor triggers full rebuild")
    func invalidSinceCursorTriggersFullRebuild() {
        let gen = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready,
            lastAppendedEntryId: "missing-cursor"
        )

        let errorResponse = PiRPCResponse(
            id: "ge-bad",
            command: "get_entries",
            success: false,
            error: "Unknown since entry id: missing-cursor"
        )
        let effects = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(
                generation: gen,
                command: .getEntries(since: "missing-cursor"),
                commandId: "ge-bad",
                response: errorResponse
            )
        )

        #expect(effects == [.reconcileEntries(generation: gen, sinceEntryId: nil)])
    }

    @Test("Oversize get_entries sets historyTruncated and suppresses repeated full-history retries")
    func oversizeSuppressesRepeatedRetries() {
        let gen = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready
        )

        _ = SessionReducer.reduce(state: &state, action: .entriesOversize(generation: gen))
        #expect(state.historyTruncated == true)

        let effects = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .agentSettled(aborted: false))
        )
        let hasFullRebuild = effects.contains {
            if case .reconcileEntries(_, sinceEntryId: nil) = $0 { return true }
            return false
        }
        #expect(hasFullRebuild == false)
    }

    @Test("Session identity mismatch on get_state invalidates and rehydrates instead of merging")
    func sessionIdentityMismatchResets() {
        let gen = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-old",
            sessionFile: URL(fileURLWithPath: "/tmp/old.jsonl"),
            workerPhase: .ready
        )

        let oldResp = PiRPCResponse(
            id: "ge-old",
            command: "get_entries",
            success: true,
            data: .object([
                "entries": .array([makeMessageEntry(id: "old-1", parentId: nil, role: "user", text: "Old message")]),
                "leafId": .string("old-1")
            ])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: gen, command: .getEntries(since: nil), commandId: "ge-old", response: oldResp)
        )
        #expect(state.timelineRows.count == 1)

        let stateResp = PiRPCResponse(
            id: "gs-1",
            command: "get_state",
            success: true,
            data: .object([
                "thinkingLevel": .string("low"),
                "isStreaming": .bool(false),
                "isCompacting": .bool(false),
                "steeringMode": .string("all"),
                "followUpMode": .string("one-at-a-time"),
                "sessionFile": .string("/tmp/new.jsonl"),
                "sessionId": .string("sess-new"),
                "sessionName": .string("New Session"),
                "autoCompactionEnabled": .bool(true),
                "messageCount": .number(0),
                "pendingMessageCount": .number(0)
            ])
        )
        let effects = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: gen, command: .getState, commandId: "gs-1", response: stateResp)
        )

        #expect(state.sessionId == "sess-new")
        #expect(state.sessionFile == URL(fileURLWithPath: "/tmp/new.jsonl"))
        #expect(state.timelineRows.isEmpty)
        #expect(state.lastAppendedEntryId == nil)
        #expect(state.activeLeafId == nil)
        #expect(effects.contains(.reconcileEntries(generation: gen, sinceEntryId: nil)))
    }

    @Test("Projects all Pi roles including bashExecution excludeFromContext and custom display")
    func projectsAllRoles() {
        var state = SessionState(
            handle: SessionHandle(),
            generation: WorkerGeneration(rawValue: 1),
            sessionId: "sess-1",
            workerPhase: .ready
        )

        let entries: [JSONValue] = [
            makeMessageEntry(id: "m1", parentId: nil, role: "system", text: "System prompt"),
            makeMessageEntry(id: "m2", parentId: "m1", role: "user", text: "Run ls"),
            .object([
                "type": .string("message"),
                "id": .string("m3"),
                "parentId": .string("m2"),
                "message": .object([
                    "role": .string("toolResult"),
                    "toolCallId": .string("tc-1"),
                    "toolName": .string("bash"),
                    "content": .array([.object(["type": .string("text"), "text": .string("file.txt")])]),
                    "isError": .bool(false)
                ])
            ]),
            .object([
                "type": .string("message"),
                "id": .string("m4"),
                "parentId": .string("m3"),
                "message": .object([
                    "role": .string("bashExecution"),
                    "command": .string("echo hi"),
                    "output": .string("hi\n"),
                    "exitCode": .number(0),
                    "cancelled": .bool(false),
                    "truncated": .bool(false),
                    "excludeFromContext": .bool(true)
                ])
            ]),
            .object([
                "type": .string("custom_message"),
                "id": .string("m5-hidden"),
                "parentId": .string("m4"),
                "customType": .string("note"),
                "content": .string("hidden"),
                "display": .bool(false)
            ]),
            .object([
                "type": .string("custom_message"),
                "id": .string("m6-visible"),
                "parentId": .string("m5-hidden"),
                "customType": .string("note"),
                "content": .string("visible"),
                "display": .bool(true)
            ]),
            .object([
                "type": .string("branch_summary"),
                "id": .string("m7"),
                "parentId": .string("m6-visible"),
                "summary": .string("Branch summary"),
                "fromId": .string("old-leaf")
            ]),
            .object([
                "type": .string("compaction"),
                "id": .string("m8"),
                "parentId": .string("m7"),
                "summary": .string("Compacted 10 messages"),
                "tokensBefore": .number(12000)
            ])
        ]

        let response = PiRPCResponse(
            id: "ge-all",
            command: "get_entries",
            success: true,
            data: .object([
                "entries": .array(entries),
                "leafId": .string("m8")
            ])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: state.generation, command: .getEntries(since: nil), commandId: "ge-all", response: response)
        )

        #expect(state.timelineRows.count == 7)
        #expect(state.timelineRows.map(\.role) == [
            .system,
            .user,
            .toolResult,
            .bashExecution,
            .custom,
            .branchSummary,
            .compactionSummary
        ])
        if case let .bashExecution(_, _, _, _, _, excludeFromContext) = state.timelineRows[3].content {
            #expect(excludeFromContext == true)
        } else {
            Issue.record("Expected bashExecution row")
        }
    }

    @Test("entry_appended does not advance lastAppendedEntryId and preserves unbroken parentId chain")
    func entryAppendedDoesNotAdvanceAuthoritativeCursor() {
        let gen = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready
        )

        let initialResponse = PiRPCResponse(
            id: "ge-1",
            command: "get_entries",
            success: true,
            data: .object([
                "entries": .array([
                    makeMessageEntry(id: "e1", parentId: nil, role: "user", text: "Root")
                ]),
                "leafId": .string("e1")
            ])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: gen, command: .getEntries(since: nil), commandId: "ge-1", response: initialResponse)
        )
        #expect(state.lastAppendedEntryId == "e1")

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .entryAppended(entry: .object([
                    "id": .string("e3-custom"),
                    "parentId": .string("e2-hidden"),
                    "type": .string("custom")
                ]))
            )
        )
        #expect(state.lastAppendedEntryId == "e1")

        let settledEffects = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .agentSettled(aborted: false))
        )
        #expect(settledEffects.contains(.reconcileEntries(generation: gen, sinceEntryId: "e1")))

        let incrementalResponse = PiRPCResponse(
            id: "ge-2",
            command: "get_entries",
            success: true,
            data: .object([
                "entries": .array([
                    makeMessageEntry(id: "e2-hidden", parentId: "e1", role: "assistant", text: "Middle"),
                    .object([
                        "type": .string("custom"),
                        "id": .string("e3-custom"),
                        "parentId": .string("e2-hidden")
                    ]),
                    makeMessageEntry(id: "e4", parentId: "e3-custom", role: "user", text: "Next")
                ]),
                "leafId": .string("e4")
            ])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: gen, command: .getEntries(since: "e1"), commandId: "ge-2", response: incrementalResponse)
        )

        #expect(state.lastAppendedEntryId == "e4")
        #expect(state.timelineRows.map(\.id) == [.entry("e1"), .entry("e2-hidden"), .entry("e4")])
    }

    @Test("Gates GUI sends during reconciliation and preserves live overlay when activity races read")
    func gatesSendsAndPreservesLiveOverlayOnRace() {
        let gen = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready
        )

        let settledEffects = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .agentSettled(aborted: false))
        )
        #expect(state.isReconcilingHistory == true)
        #expect(settledEffects.contains(.reconcileEntries(generation: gen, sinceEntryId: nil)))

        let gatedSubmit = SessionReducer.reduce(
            state: &state,
            action: .submit(message: "blocked", images: [], streamingBehavior: nil, commandId: "cmd-gated-1")
        )
        let gatedSteer = SessionReducer.reduce(
            state: &state,
            action: .steer(message: "blocked", images: [], commandId: "cmd-gated-2")
        )
        let gatedFollowUp = SessionReducer.reduce(
            state: &state,
            action: .followUp(message: "blocked", images: [], commandId: "cmd-gated-3")
        )
        #expect(gatedSubmit.isEmpty)
        #expect(gatedSteer.isEmpty)
        #expect(gatedFollowUp.isEmpty)

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .agentStart)
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .messageStart(message: .object([
                    "role": .string("user"),
                    "content": .array([.object(["type": .string("text"), "text": .string("Live message")])])
                ]))
            )
        )
        #expect(state.timelineRows.count == 1)

        let staleEntriesResponse = PiRPCResponse(
            id: "ge-stale",
            command: "get_entries",
            success: true,
            data: .object([
                "entries": .array([
                    makeMessageEntry(id: "e1", parentId: nil, role: "user", text: "Earlier")
                ]),
                "leafId": .string("e1")
            ])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(
                generation: gen,
                command: .getEntries(since: nil),
                commandId: "ge-stale",
                response: staleEntriesResponse
            )
        )

        #expect(state.isReconcilingHistory == false)
        #expect(state.needsDeferredReconciliation == true)
        #expect(state.streamingOverlay.rows.count == 1)
        #expect(state.authoritativeRows.isEmpty)
        #expect(state.lastAppendedEntryId == nil)

        let deferredSettled = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .agentSettled(aborted: false))
        )
        #expect(state.isReconcilingHistory == true)
        #expect(state.needsDeferredReconciliation == false)
        #expect(deferredSettled.contains(.reconcileEntries(generation: gen, sinceEntryId: nil)))

        let quietResponse = PiRPCResponse(
            id: "ge-quiet",
            command: "get_entries",
            success: true,
            data: .object([
                "entries": .array([
                    makeMessageEntry(id: "e1", parentId: nil, role: "user", text: "Earlier"),
                    makeMessageEntry(id: "e2", parentId: "e1", role: "user", text: "Live message")
                ]),
                "leafId": .string("e2")
            ])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(
                generation: gen,
                command: .getEntries(since: nil),
                commandId: "ge-quiet",
                response: quietResponse
            )
        )

        #expect(state.isReconcilingHistory == false)
        #expect(state.needsDeferredReconciliation == false)
        #expect(state.streamingOverlay.rows.isEmpty)
        #expect(state.timelineRows.map(\.id) == [.entry("e1"), .entry("e2")])
    }

    @Test("applyEntriesResult prunes inactive tools while preserving active ones")
    func applyEntriesResultPrunesInactiveTools() throws {
        var state = SessionState(
            tools: [
                "settled-parent": ToolCallItem(
                    toolCallId: "settled-parent",
                    toolName: "codemode",
                    isActive: false,
                    sequence: 0
                ),
                "settled-nested": ToolCallItem(
                    toolCallId: "settled-parent/1",
                    parentToolCallId: "settled-parent",
                    toolName: "read",
                    isActive: false,
                    sequence: 1
                ),
                "still-running": ToolCallItem(
                    toolCallId: "still-running",
                    toolName: "bash",
                    isActive: true,
                    sequence: 2
                )
            ]
        )
        let response = PiRPCResponse(
            success: true,
            data: .object([
                "entries": .array([makeMessageEntry(id: "e1", parentId: nil, role: "user", text: "Hi")]),
                "leafId": .string("e1")
            ])
        )
        let result = try response.decodeEntries()

        let applied = SessionReconciler.applyEntriesResult(state: &state, result: result, wasIncremental: false)

        #expect(applied)
        #expect(state.tools.keys.sorted() == ["still-running"])
        #expect(state.tools["still-running"]?.isActive == true)
    }

    @Test("TimelineMessageParser decodes toolResult nestedCalls metadata")
    func parsesToolResultNestedCalls() throws {
        let message: JSONValue = .object([
            "role": .string("toolResult"),
            "toolCallId": .string("cm-1"),
            "toolName": .string("codemode"),
            "content": .array([.object(["type": .string("text"), "text": .string("done")])]),
            "isError": .bool(false),
            "nestedCalls": .object([
                "complete": .bool(false),
                "calls": .array([
                    .object([
                        "id": .string("cm-1/1"),
                        "name": .string("read"),
                        "arguments": .object(["path": .string("Sources/App.swift")]),
                        "argumentsBytes": .number(32),
                        "status": .string("ok"),
                        "durationMs": .number(4.5)
                    ]),
                    .object([
                        "id": .string("cm-1/2"),
                        "name": .string("bash"),
                        "argumentsBytes": .number(99999),
                        "status": .string("error"),
                        "durationMs": .number(15),
                        "error": .string("command failed")
                    ]),
                    .object([
                        "id": .string("cm-1/3"),
                        "name": .string("grep"),
                        "arguments": .object(["pattern": .string("Needle")]),
                        "status": .string("unfinished")
                    ])
                ])
            ])
        ])

        let row = try #require(TimelineMessageParser.parseMessageRow(
            message: message,
            id: .entry("r1"),
            entryId: "r1",
            parentId: "a1"
        ))

        guard case let .toolResult(toolCallId, toolName, _, isError, _, nestedCalls) = row.content else {
            Issue.record("Expected toolResult row")
            return
        }
        #expect(toolCallId == "cm-1")
        #expect(toolName == "codemode")
        #expect(!isError)
        let parsed = try #require(nestedCalls)
        #expect(parsed.complete == false)
        #expect(parsed.calls.count == 3)

        #expect(parsed.calls[0].id == "cm-1/1")
        #expect(parsed.calls[0].name == "read")
        #expect(parsed.calls[0].arguments == .object(["path": .string("Sources/App.swift")]))
        #expect(parsed.calls[0].argumentsText.contains("App.swift"))
        #expect(parsed.calls[0].status == .ok)
        #expect(parsed.calls[0].durationMs == 4.5)
        #expect(parsed.calls[0].error == nil)

        #expect(parsed.calls[1].id == "cm-1/2")
        #expect(parsed.calls[1].name == "bash")
        #expect(parsed.calls[1].arguments == nil)
        #expect(parsed.calls[1].argumentsText.isEmpty)
        #expect(parsed.calls[1].status == .error)
        #expect(parsed.calls[1].durationMs == 15)
        #expect(parsed.calls[1].error == "command failed")

        #expect(parsed.calls[2].id == "cm-1/3")
        #expect(parsed.calls[2].status == .unfinished)
        #expect(parsed.calls[2].durationMs == nil)
        #expect(parsed.calls[2].error == nil)
    }
}

@Suite("LocalSessionHistoryReader Tests")
struct LocalSessionHistoryReaderTests {
    private func writeLines(_ objects: [[String: Any]], to url: URL) throws {
        var data = Data()
        for object in objects {
            data.append(try JSONSerialization.data(withJSONObject: object))
            data.append(10)
        }
        try data.write(to: url)
    }

    @Test("Reads multi-entry Pi V3 JSONL, projects active branch, and respects preferredLeafId")
    func readsMultiEntryAndProjectsActiveBranch() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appending(path: "session.jsonl")
        let records: [[String: Any]] = [
            ["type": "session", "version": 3, "id": "sess-local", "timestamp": "2026-01-01T00:00:00.000Z", "cwd": workspace.path],
            ["type": "message", "id": "e1", "parentId": NSNull(), "message": ["role": "user", "content": "Root"]],
            ["type": "model_change", "id": "e2", "parentId": "e1", "provider": "openai", "modelId": "gpt-6"],
            ["type": "message", "id": "e3-abandoned", "parentId": "e2", "message": ["role": "assistant", "content": "Abandoned"]],
            ["type": "message", "id": "e4-active", "parentId": "e2", "message": ["role": "assistant", "content": "Active"]],
            ["type": "message", "id": "e5-leaf", "parentId": "e4-active", "message": ["role": "user", "content": "Follow up"]]
        ]
        try writeLines(records, to: file)

        let result = try await LocalSessionHistoryReader.read(from: file)
        #expect(result.sessionId == "sess-local")
        #expect(result.workingDirectory == workspace.standardizedFileURL)
        #expect(result.truncated == false)
        #expect(result.lastEntryId == "e5-leaf")
        #expect(result.leafId == "e5-leaf")
        #expect(result.entriesById.count == 5)

        let rows = SessionReconciler.projectActiveBranch(entriesById: result.entriesById, leafId: result.leafId)
        #expect(rows.map(\.id) == [.entry("e1"), .entry("e4-active"), .entry("e5-leaf")])

        let preferredResult = try await LocalSessionHistoryReader.read(from: file, preferredLeafId: "e3-abandoned")
        #expect(preferredResult.leafId == "e3-abandoned")
        let preferredRows = SessionReconciler.projectActiveBranch(
            entriesById: preferredResult.entriesById,
            leafId: preferredResult.leafId
        )
        #expect(preferredRows.map(\.id) == [.entry("e1"), .entry("e3-abandoned")])
    }

    @Test("Skips oversize or corrupt single lines with truncated = true while retaining surrounding messages")
    func skipsOversizeAndCorruptLines() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appending(path: "mixed.jsonl")
        let header = #"{"type":"session","version":3,"id":"sess-mixed","timestamp":"2026-01-01T00:00:00.000Z","cwd":"/tmp"}"#
        let e1 = #"{"type":"message","id":"e1","parentId":null,"message":{"role":"user","content":"First"}}"#
        let bigText = String(repeating: "A", count: 800)
        let oversize = #"{"type":"message","id":"e2-big","parentId":"e1","message":{"role":"assistant","content":"\#(bigText)"}}"#
        let corrupt = "{not-valid-json"
        let e3 = #"{"type":"message","id":"e3","parentId":"e1","message":{"role":"assistant","content":"After"}}"#
        let content = [header, e1, oversize, corrupt, e3].joined(separator: "\n") + "\n"
        try Data(content.utf8).write(to: file)

        let result = try await LocalSessionHistoryReader.read(
            from: file,
            maxLineBytes: 512,
            maxTotalBytes: 1024 * 1024,
            maxEntries: 100
        )

        #expect(result.truncated == true)
        #expect(result.entriesById.keys.sorted() == ["e1", "e3"])
        #expect(result.leafId == "e3")
        let rows = SessionReconciler.projectActiveBranch(entriesById: result.entriesById, leafId: result.leafId)
        #expect(rows.map(\.id) == [.entry("e1"), .entry("e3")])
    }

    @Test("Honors maxTotalBytes and maxEntries limits with truncated = true")
    func honorsTotalByteAndEntryLimits() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appending(path: "bounded.jsonl")
        let records: [[String: Any]] = [
            ["type": "session", "version": 3, "id": "sess-bounded", "timestamp": "2026-01-01T00:00:00.000Z", "cwd": "/tmp"],
            ["type": "message", "id": "e1", "parentId": NSNull(), "message": ["role": "user", "content": String(repeating: "x", count: 120)]],
            ["type": "message", "id": "e2", "parentId": "e1", "message": ["role": "assistant", "content": String(repeating: "y", count: 120)]],
            ["type": "message", "id": "e3", "parentId": "e2", "message": ["role": "user", "content": String(repeating: "z", count: 120)]]
        ]
        try writeLines(records, to: file)

        let byteBounded = try await LocalSessionHistoryReader.read(
            from: file,
            maxLineBytes: 4096,
            maxTotalBytes: 320,
            maxEntries: 100
        )
        #expect(byteBounded.truncated == true)
        #expect(byteBounded.entriesById.count < 3)

        let entryBounded = try await LocalSessionHistoryReader.read(
            from: file,
            maxLineBytes: 4096,
            maxTotalBytes: 1024 * 1024,
            maxEntries: 2
        )
        #expect(entryBounded.truncated == true)
        #expect(entryBounded.entriesById.count == 2)
        #expect(entryBounded.leafId == "e2")
    }

    @Test("Propagates task cancellation")
    func propagatesTaskCancellation() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appending(path: "cancel.jsonl")
        try writeLines([
            ["type": "session", "version": 3, "id": "sess-cancel", "timestamp": "2026-01-01T00:00:00.000Z", "cwd": "/tmp"],
            ["type": "message", "id": "e1", "parentId": NSNull(), "message": ["role": "user", "content": "Hello"]]
        ], to: file)

        let task = Task {
            try await LocalSessionHistoryReader.read(from: file)
        }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
        }
    }
}
