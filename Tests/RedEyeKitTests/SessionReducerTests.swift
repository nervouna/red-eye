import Foundation
import RedEyeKit
import Testing

@Suite("SessionReducer Tests")
struct SessionReducerTests {
    @Test("Independent dimensions: active tool and blocking dialog coexist with needsInput precedence")
    func activeToolAndBlockingDialogCoexist() {
        var state = SessionState(
            handle: SessionHandle(),
            generation: WorkerGeneration(rawValue: 1),
            sessionId: "sess-1",
            workerPhase: .ready
        )

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: state.generation,
                event: .toolExecutionStart(
                    toolCallId: "tc-1",
                    toolName: "read",
                    args: .object(["path": .string("README.md")]),
                    parentToolCallId: nil
                )
            )
        )
        #expect(state.tools["tc-1"]?.isActive == true)
        #expect(state.tools["tc-1"]?.isExpanded == false)
        #expect(state.sidebarStatus == .working)

        _ = SessionReducer.reduce(
            state: &state,
            action: .extensionUIRequest(
                generation: state.generation,
                request: .confirm(id: "dlg-1", title: "Confirm", message: "Proceed?", timeout: 15)
            )
        )

        #expect(state.tools["tc-1"]?.isActive == true)
        #expect(state.blockingDialogs.count == 1)
        #expect(state.sidebarStatus == .needsInput)
    }

    @Test("isStreaming false during retry or compaction keeps working status")
    func isStreamingFalseDuringRetryOrCompaction() {
        var state = SessionState(
            handle: SessionHandle(),
            generation: WorkerGeneration(rawValue: 1),
            sessionId: "sess-1",
            workerPhase: .ready
        )

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: state.generation,
                event: .autoRetryStart(attempt: 1, maxAttempts: 3, delayMs: 1000, errorMessage: "rate limit")
            )
        )
        #expect(state.sidebarStatus == .working)

        let rpcStateData: JSONValue = .object([
            "thinkingLevel": .string("medium"),
            "isStreaming": .bool(false),
            "isCompacting": .bool(false),
            "steeringMode": .string("one-at-a-time"),
            "followUpMode": .string("all"),
            "sessionFile": .string("/tmp/sess-1.jsonl"),
            "sessionId": .string("sess-1"),
            "autoCompactionEnabled": .bool(true),
            "messageCount": .number(2),
            "pendingMessageCount": .number(0)
        ])
        let response = PiRPCResponse(
            id: "cmd-state",
            command: "get_state",
            success: true,
            data: rpcStateData
        )

        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: state.generation, command: .getState, commandId: "cmd-state", response: response)
        )

        if case let .retrying(attempt, maxAttempts, delayMs, error) = state.runPhase {
            #expect(attempt == 1)
            #expect(maxAttempts == 3)
            #expect(delayMs == 1000)
            #expect(error == "rate limit")
        } else {
            Issue.record("Expected retrying runPhase to remain active")
        }
        #expect(state.sidebarStatus == .working)

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: state.generation, event: .compactionStart(reason: .threshold))
        )
        #expect(state.runPhase == .compacting(reason: "threshold"))
        #expect(state.sidebarStatus == .working)

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: state.generation, event: .agentEnd(messages: [], willRetry: false))
        )
        #expect(state.runPhase == .compacting(reason: "threshold"))
    }

    @Test("Handled receipt starts no run and agent_settled preserves final error banner")
    func handledReceiptAndSettledErrorBanner() {
        var state = SessionState(
            handle: SessionHandle(),
            generation: WorkerGeneration(rawValue: 1),
            sessionId: "sess-1",
            workerPhase: .ready
        )

        _ = SessionReducer.reduce(
            state: &state,
            action: .submit(message: "/mcp", images: [], streamingBehavior: nil, commandId: "cmd-1")
        )
        #expect(state.submission == .sending(commandId: "cmd-1"))

        let handledResponse = PiRPCResponse(
            id: "cmd-1",
            command: "prompt",
            success: true,
            data: .object(["disposition": .string("handled")])
        )
        let handledEffects = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(
                generation: state.generation,
                command: .prompt(message: "/mcp", images: nil, streamingBehavior: nil),
                commandId: "cmd-1",
                response: handledResponse
            )
        )
        #expect(state.submission == .accepted(.handled))
        #expect(state.runPhase == .idle)
        #expect(state.sidebarStatus == .ready)
        #expect(handledEffects == [.refreshSessionState(generation: state.generation)])

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: state.generation, event: .agentStart)
        )
        #expect(state.runPhase == .working)

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: state.generation, event: .agentSettled(aborted: true))
        )
        #expect(state.runPhase == .idle)
        #expect(state.lastError != nil)
        #expect(state.sidebarStatus == .interrupted)
    }

    @Test("An older handled receipt leaves the newer submission pending", arguments: [
        SessionAction.submit(message: "first", commandId: "cmd1"),
        .steer(message: "first", commandId: "cmd1"),
        .followUp(message: "first", commandId: "cmd1")
    ])
    func olderSubmissionReceipt(first: SessionAction) {
        var state = SessionState(workerPhase: .ready)
        let generation = state.generation
        let sent = SessionReducer.reduce(state: &state, action: first)
        guard case let .sendCommand(_, _, command)? = sent.first else {
            Issue.record("Expected the first submission to send a command")
            return
        }
        _ = SessionReducer.reduce(state: &state, action: .followUp(message: "second", commandId: "cmd2"))

        let effects = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(
                generation: generation,
                command: command,
                commandId: "cmd1",
                response: PiRPCResponse(success: true, data: .object(["disposition": .string("handled")]))
            )
        )
        #expect(effects == [.refreshSessionState(generation: generation)])
        #expect(state.submission == .sending(commandId: "cmd2"))

        _ = SessionReducer.reduce(
            state: &state,
            action: .commandLost(generation: generation, commandId: "cmd1", reason: "Already resolved")
        )
        #expect(state.submission == .sending(commandId: "cmd2"))

        let lostEffects = SessionReducer.reduce(
            state: &state,
            action: .commandLost(generation: generation, commandId: "cmd2", reason: "Lost reply")
        )
        #expect(state.submission == .unknownOutcome("Lost reply"))
        #expect(lostEffects.isEmpty)
    }

    @Test("A lost older submission remains visible after the newer receipt")
    func olderSubmissionLoss() {
        var state = SessionState(workerPhase: .ready)
        let generation = state.generation
        _ = SessionReducer.reduce(state: &state, action: .followUp(message: "first", commandId: "cmd1"))
        _ = SessionReducer.reduce(state: &state, action: .steer(message: "second", commandId: "cmd2"))

        _ = SessionReducer.reduce(
            state: &state,
            action: .commandLost(generation: generation, commandId: "cmd1", reason: "Lost reply")
        )
        #expect(state.submission == .unknownOutcome("Lost reply"))

        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(
                generation: generation,
                command: .steer(message: "second", images: nil),
                commandId: "cmd2",
                response: PiRPCResponse(success: true, data: .object(["disposition": .string("queued")]))
            )
        )
        #expect(state.submission == .unknownOutcome("Lost reply"))
        _ = SessionReducer.reduce(state: &state, action: .dismissError)
        #expect(state.sidebarStatus == .ready)
    }

    @Test("Sidebar status precedence covers all six states")
    func sidebarStatusPrecedence() {
        var state = SessionState(handle: SessionHandle())
        #expect(state.sidebarStatus == .draft)

        state.sessionFile = URL(fileURLWithPath: "/tmp/saved.jsonl")
        #expect(state.sidebarStatus == .saved)

        state.workerPhase = .ready
        #expect(state.sidebarStatus == .ready)

        state.queue.followUp = ["next"]
        #expect(state.sidebarStatus == .working)

        state.submission = .unknownOutcome("lost pipe")
        #expect(state.sidebarStatus == .interrupted)

        state.blockingDialogs = [
            PendingExtensionDialog(
                generation: state.generation,
                request: .input(id: "req-1", title: "Name", placeholder: nil, timeout: nil)
            )
        ]
        #expect(state.sidebarStatus == .needsInput)
    }

    private func makeMessageUpdateEvent(_ assistantEvent: [String: JSONValue]) throws -> PiRPCEvent {
        let payload: JSONValue = .object([
            "type": .string("message_update"),
            "assistantMessageEvent": .object(assistantEvent)
        ])
        let data = try JSONEncoder().encode(payload)
        let record = try PiRPCInboundRecord.decode(data: data)
        guard case let .event(event) = record else {
            throw PiRPCDecodeError.expectedObject
        }
        return event
    }

    @Test("Streaming assembly by contentIndex and replacement on message_end")
    func streamingAssemblyAndReplacement() throws {
        var state = SessionState(
            handle: SessionHandle(),
            generation: WorkerGeneration(rawValue: 1),
            sessionId: "sess-1",
            workerPhase: .ready
        )
        let gen = state.generation

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .messageStart(message: .object(["role": .string("assistant")])))
        )

        let updates: [[String: JSONValue]] = [
            ["type": .string("thinking_start"), "contentIndex": .number(0)],
            ["type": .string("thinking_delta"), "contentIndex": .number(0), "delta": .string("Let me ")],
            ["type": .string("text_start"), "contentIndex": .number(1)],
            ["type": .string("text_delta"), "contentIndex": .number(1), "delta": .string("Checking ")],
            ["type": .string("thinking_delta"), "contentIndex": .number(0), "delta": .string("think.")],
            ["type": .string("thinking_end"), "contentIndex": .number(0), "content": .string("Let me think.")],
            ["type": .string("text_delta"), "contentIndex": .number(1), "delta": .string("now.")],
            ["type": .string("text_end"), "contentIndex": .number(1), "content": .string("Checking now.")],
            ["type": .string("toolcall_start"), "contentIndex": .number(2), "id": .string("tc-9"), "toolName": .string("bash")],
            ["type": .string("toolcall_delta"), "contentIndex": .number(2), "delta": .string("{\"command\":\"ls\"}")],
            [
                "type": .string("toolcall_end"),
                "contentIndex": .number(2),
                "toolCall": .object([
                    "id": .string("tc-9"),
                    "name": .string("bash"),
                    "arguments": .object(["command": .string("ls")])
                ])
            ]
        ]

        for delta in updates {
            let event = try makeMessageUpdateEvent(delta)
            _ = SessionReducer.reduce(
                state: &state,
                action: .rpcEvent(generation: gen, event: event)
            )
        }

        let streamed = state.timelineRows
        #expect(streamed.count == 1)
        if case let .assistant(blocks, isStreaming, _, _) = streamed[0].content {
            #expect(isStreaming == true)
            #expect(blocks.count == 3)
            if case let .thinking(_, text) = blocks[0] {
                #expect(text == "Let me think.")
            } else {
                Issue.record("Expected thinking block at index 0")
            }
            if case let .text(_, text) = blocks[1] {
                #expect(text == "Checking now.")
            } else {
                Issue.record("Expected text block at index 1")
            }
            if case let .toolCall(_, toolCallId, name, _, _) = blocks[2] {
                #expect(toolCallId == "tc-9")
                #expect(name == "bash")
            } else {
                Issue.record("Expected toolCall block at index 2")
            }
        } else {
            Issue.record("Expected assistant row")
        }

        let finalMessage: JSONValue = .object([
            "role": .string("assistant"),
            "content": .array([
                .object(["type": .string("text"), "text": .string("Done.")])
            ]),
            "stopReason": .string("stop")
        ])
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .messageEnd(message: finalMessage))
        )

        #expect(state.timelineRows.count == 1)
        #expect(state.timelineRows[0].id == streamed[0].id)
        if case let .assistant(blocks, isStreaming, stopReason, _) = state.timelineRows[0].content {
            #expect(isStreaming == false)
            #expect(stopReason == "stop")
            #expect(blocks.count == 1)
            if case let .text(_, text) = blocks[0] {
                #expect(text == "Done.")
            } else {
                Issue.record("Expected final text block")
            }
        } else {
            Issue.record("Expected finalized assistant row")
        }
    }

    @Test("Stop Run clears queue before abort and preserves draft")
    func stopRunSequence() {
        var state = SessionState(
            handle: SessionHandle(),
            generation: WorkerGeneration(rawValue: 2),
            sessionId: "sess-1",
            workerPhase: .ready,
            runPhase: .working,
            draftText: "unsent draft"
        )
        state.queue.steering = ["steer-1"]
        state.queue.followUp = ["follow-1", "follow-2"]

        let stopEffects = SessionReducer.reduce(
            state: &state,
            action: .stopRun(clearQueueCommandId: "cq-1", abortCommandId: "ab-1")
        )
        #expect(stopEffects == [
            .sendCommand(generation: state.generation, id: "cq-1", command: .clearQueue)
        ])
        #expect(state.runPhase == .stopping)

        let blockedSend = SessionReducer.reduce(
            state: &state,
            action: .submit(message: "blocked", images: [], streamingBehavior: nil, commandId: "p-1")
        )
        #expect(blockedSend.isEmpty)

        let clearResponse = PiRPCResponse(
            id: "cq-1",
            command: "clear_queue",
            success: true,
            data: .object([
                "steering": .array([.string("steer-1")]),
                "followUp": .array([.string("follow-1"), .string("follow-2")])
            ])
        )
        let afterClear = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: state.generation, command: .clearQueue, commandId: "cq-1", response: clearResponse)
        )
        #expect(state.queue.recoveredQueueText == ["steer-1", "follow-1", "follow-2"])
        #expect(state.queue.steering.isEmpty)
        #expect(state.queue.followUp.isEmpty)
        #expect(state.draftText == "unsent draft")
        #expect(afterClear == [
            .sendCommand(generation: state.generation, id: "ab-1", command: .abort)
        ])

        let abortResponse = PiRPCResponse(id: "ab-1", command: "abort", success: true)
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: state.generation, command: .abort, commandId: "ab-1", response: abortResponse)
        )
        #expect(state.runPhase == .idle)
        #expect(state.lastError == nil)
    }

    @Test("Stop Run distinguishes clear_queue failure from abort")
    func stopRunClearQueueFailure() {
        var state = SessionState(
            handle: SessionHandle(),
            generation: WorkerGeneration(rawValue: 1),
            sessionId: "sess-1",
            workerPhase: .ready,
            runPhase: .working
        )

        _ = SessionReducer.reduce(
            state: &state,
            action: .stopRun(clearQueueCommandId: "cq-2", abortCommandId: "ab-2")
        )
        let failedClear = PiRPCResponse(
            id: "cq-2",
            command: "clear_queue",
            success: false,
            error: "queue locked"
        )
        let effects = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: state.generation, command: .clearQueue, commandId: "cq-2", response: failedClear)
        )

        #expect(state.lastError?.contains("queue locked") == true)
        #expect(effects == [
            .sendCommand(generation: state.generation, id: "ab-2", command: .abort)
        ])
    }

    @Test("Dialogs enforce generation gating, answer-once idempotency, timeout, and dirty-draft prefill")
    func dialogsAndDirtyDraft() {
        let gen1 = WorkerGeneration(rawValue: 1)
        let gen2 = WorkerGeneration(rawValue: 2)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen2,
            sessionId: "sess-1",
            workerPhase: .ready,
            draftText: "already typing"
        )

        let staleEffects = SessionReducer.reduce(
            state: &state,
            action: .extensionUIRequest(
                generation: gen1,
                request: .select(id: "stale", title: "Pick", options: ["A"], timeout: 10)
            )
        )
        #expect(staleEffects.isEmpty)
        #expect(state.blockingDialogs.isEmpty)

        let uiEffects = SessionReducer.reduce(
            state: &state,
            action: .extensionUIRequest(
                generation: gen2,
                request: .select(id: "sel-1", title: "Pick", options: ["A", "B"], timeout: 20)
            )
        )
        #expect(state.blockingDialogs.count == 1)
        #expect(uiEffects == [
            .scheduleDialogTimeout(generation: gen2, requestId: "sel-1", timeoutSeconds: 20)
        ])

        let firstAnswer = SessionReducer.reduce(
            state: &state,
            action: .answerDialog(generation: gen2, requestId: "sel-1", response: .value(id: "sel-1", value: "A"))
        )
        #expect(state.blockingDialogs.isEmpty)
        #expect(firstAnswer == [
            .cancelDialogTimeout(generation: gen2, requestId: "sel-1"),
            .sendExtensionUIResponse(generation: gen2, response: .value(id: "sel-1", value: "A"))
        ])

        let duplicateAnswer = SessionReducer.reduce(
            state: &state,
            action: .answerDialog(generation: gen2, requestId: "sel-1", response: .value(id: "sel-1", value: "B"))
        )
        #expect(duplicateAnswer.isEmpty)

        _ = SessionReducer.reduce(
            state: &state,
            action: .extensionUIRequest(
                generation: gen2,
                request: .editor(id: "ed-1", title: "Edit", prefill: "hello")
            )
        )
        let timeoutEffects = SessionReducer.reduce(
            state: &state,
            action: .dialogTimedOut(generation: gen2, requestId: "ed-1")
        )
        #expect(state.blockingDialogs.isEmpty)
        #expect(timeoutEffects == [
            .sendExtensionUIResponse(generation: gen2, response: .cancelled(id: "ed-1"))
        ])

        _ = SessionReducer.reduce(
            state: &state,
            action: .extensionUIRequest(
                generation: gen2,
                request: .setEditorText(id: "prefill-1", text: "extension text")
            )
        )
        #expect(state.draftText == "already typing")
        #expect(state.pendingPrefill == "extension text")

        _ = SessionReducer.reduce(state: &state, action: .dismissPrefill(accept: true))
        #expect(state.draftText == "extension text")
        #expect(state.pendingPrefill == nil)
    }

    @Test("Unexpected exit sets unknownOutcome and interrupted, preserves draft, never resends")
    func unexpectedExitRecovery() {
        let gen = WorkerGeneration(rawValue: 3)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready,
            runPhase: .working,
            submission: .sending(commandId: "cmd-99"),
            draftText: "keep my draft"
        )
        state.blockingDialogs = [
            PendingExtensionDialog(
                generation: gen,
                request: .confirm(id: "dlg-9", title: "Confirm", message: "Ok?", timeout: nil)
            )
        ]

        let effects = SessionReducer.reduce(
            state: &state,
            action: .workerUnexpectedExit(generation: gen, reason: "Exited with status 1")
        )

        #expect(state.workerPhase == .failed("Exited with status 1"))
        #expect(state.submission == .unknownOutcome("Exited with status 1"))
        #expect(state.runPhase == .interrupted("Exited with status 1"))
        #expect(state.draftText == "keep my draft")
        #expect(state.blockingDialogs.isEmpty)
        #expect(state.sidebarStatus == .interrupted)
        #expect(effects.isEmpty)
    }

    @Test("Ending or replacing a worker recovers its queue and ends live work", arguments: [
        SessionAction.workerUnexpectedExit(generation: .initial, reason: "Lost worker"),
        .workerClosed(generation: .initial),
        .workerFailed(generation: .initial, error: "Worker failed"),
        .workerStarting(generation: WorkerGeneration(rawValue: 2))
    ])
    func workerEndsLiveWork(action: SessionAction) {
        let nextGeneration = WorkerGeneration(rawValue: 2)
        var state = SessionState(
            workerPhase: .ready,
            runPhase: .working,
            queue: QueueState(steering: ["steer"], followUp: ["follow up", "follow up"], recoveredQueueText: ["prior"]),
            directShellCommandId: "sh-1"
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: state.generation,
                event: .toolExecutionStart(
                    toolCallId: "tc-1",
                    toolName: "read",
                    args: .object(["path": .string("README.md")]),
                    parentToolCallId: nil
                )
            )
        )

        let effects = SessionReducer.reduce(state: &state, action: action)
        #expect(effects.isEmpty)
        #expect(state.tools["tc-1"]?.isActive == false)
        #expect(state.queue.steering.isEmpty)
        #expect(state.queue.followUp.isEmpty)
        #expect(state.queue.recoveredQueueText == ["prior", "steer", "follow up", "follow up"])
        #expect(state.directShellCommandId == nil)

        if state.generation != nextGeneration {
            _ = SessionReducer.reduce(state: &state, action: .workerStarting(generation: nextGeneration))
        }
        _ = SessionReducer.reduce(state: &state, action: .workerReady(generation: nextGeneration))
        _ = SessionReducer.reduce(state: &state, action: .dismissError)

        #expect(state.queue.recoveredQueueText == ["prior", "steer", "follow up", "follow up"])
        #expect(state.sidebarStatus == .ready)
    }

    @Test("Queue update replaces lists and direct shell correlates by commandId")
    func queueAndDirectShell() {
        let gen = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready
        )

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .queueUpdate(steering: ["s1"], followUp: ["f1", "f2"])
            )
        )
        #expect(state.queue.steering == ["s1"])
        #expect(state.queue.followUp == ["f1", "f2"])
        #expect(state.timelineRows.isEmpty)

        _ = SessionReducer.reduce(
            state: &state,
            action: .runDirectShell(command: "pwd", excludeFromContext: true, commandId: "sh-1")
        )
        #expect(state.directShellCommandId == "sh-1")
        #expect(state.sidebarStatus == .working)

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .bashExecutionUpdate(id: "sh-1", delta: "/tmp\n"))
        )
        #expect(state.directShellOutput == "/tmp\n")
    }

    @Test("message_end replaces user, toolResult, and post-done/error assistant rows in place without duplicates")
    func messageEndReplacesInPlaceWithoutDuplicates() throws {
        let gen = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready
        )

        let userStart: JSONValue = .object([
            "role": .string("user"),
            "content": .array([.object(["type": .string("text"), "text": .string("Hi")])])
        ])
        let userEnd: JSONValue = .object([
            "role": .string("user"),
            "content": .array([.object(["type": .string("text"), "text": .string("Hi!")])])
        ])
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .messageStart(message: userStart))
        )
        #expect(state.timelineRows.count == 1)
        let userRowId = state.timelineRows[0].id

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .messageEnd(message: userEnd))
        )
        #expect(state.timelineRows.count == 1)
        #expect(state.timelineRows[0].id == userRowId)
        if case let .user(blocks) = state.timelineRows[0].content,
           case let .text(_, text) = blocks.first {
            #expect(text == "Hi!")
        } else {
            Issue.record("Expected updated user row")
        }

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .messageStart(message: .object(["role": .string("assistant")]))
            )
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: try makeMessageUpdateEvent([
                    "type": .string("text_delta"),
                    "contentIndex": .number(0),
                    "delta": .string("Hello")
                ])
            )
        )
        let doneMessage: JSONValue = .object([
            "role": .string("assistant"),
            "content": .array([.object(["type": .string("text"), "text": .string("Hello")])]),
            "stopReason": .string("stop")
        ])
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: try makeMessageUpdateEvent([
                    "type": .string("done"),
                    "reason": .string("stop"),
                    "message": doneMessage
                ])
            )
        )
        #expect(state.timelineRows.count == 2)
        let assistantRowId = state.timelineRows[1].id

        let finalAssistant: JSONValue = .object([
            "role": .string("assistant"),
            "content": .array([.object(["type": .string("text"), "text": .string("Hello world")])]),
            "stopReason": .string("stop")
        ])
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .messageEnd(message: finalAssistant))
        )
        #expect(state.timelineRows.count == 2)
        #expect(state.timelineRows[1].id == assistantRowId)
        if case let .assistant(blocks, isStreaming, stopReason, _) = state.timelineRows[1].content,
           case let .text(_, text) = blocks.first {
            #expect(isStreaming == false)
            #expect(stopReason == "stop")
            #expect(text == "Hello world")
        } else {
            Issue.record("Expected replaced assistant row")
        }

        let toolStart: JSONValue = .object([
            "role": .string("toolResult"),
            "toolCallId": .string("tc-1"),
            "toolName": .string("read"),
            "content": .array([.object(["type": .string("text"), "text": .string("part")])]),
            "isError": .bool(false)
        ])
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .messageStart(message: toolStart))
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .messageEnd(message: toolStart))
        )
        #expect(state.timelineRows.count == 3)
        #expect(state.timelineRows.map(\.role) == [.user, .assistant, .toolResult])
    }

    @Test("commandLost clears get_entries reconciliation and stopRun waiting states without resending")
    func commandLostClearsReconciliationAndStopRunWaitingStates() {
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
        #expect(settledEffects.contains(.reconcileEntries(generation: gen, sinceEntryId: nil)))
        #expect(state.isReconcilingHistory == true)

        _ = SessionReducer.reduce(
            state: &state,
            action: .reconciliationCommandSent(generation: gen, commandId: "ge-lost")
        )
        #expect(state.pendingReconciliationCommandId == "ge-lost")

        let blockedEffects = SessionReducer.reduce(
            state: &state,
            action: .submit(message: "blocked", images: [], streamingBehavior: nil, commandId: "p-blocked")
        )
        #expect(blockedEffects.isEmpty)

        let lostEntriesEffects = SessionReducer.reduce(
            state: &state,
            action: .commandLost(generation: gen, commandId: "ge-lost", reason: "get_entries timed out")
        )
        #expect(lostEntriesEffects.isEmpty)
        #expect(state.isReconcilingHistory == false)
        #expect(state.pendingReconciliationCommandId == nil)
        #expect(state.reconciliationStartedRevision == nil)
        #expect(state.needsDeferredReconciliation == true)
        #expect(state.lastError == "get_entries timed out")

        let unblockedSend = SessionReducer.reduce(
            state: &state,
            action: .submit(message: "next", images: [], streamingBehavior: nil, commandId: "p-next")
        )
        #expect(unblockedSend == [
            .sendCommand(
                generation: gen,
                id: "p-next",
                command: .prompt(message: "next", images: nil, streamingBehavior: nil)
            )
        ])

        state.submission = .idle
        state.lastError = nil
        state.runPhase = .working
        _ = SessionReducer.reduce(
            state: &state,
            action: .stopRun(clearQueueCommandId: "cq-lost", abortCommandId: "ab-unused")
        )
        #expect(state.stopRunState == .clearingQueue(clearQueueCommandId: "cq-lost", abortCommandId: "ab-unused"))

        let lostClearEffects = SessionReducer.reduce(
            state: &state,
            action: .commandLost(generation: gen, commandId: "cq-lost", reason: "clear_queue lost")
        )
        #expect(lostClearEffects.isEmpty)
        #expect(state.stopRunState == .idle)
        #expect(state.runPhase == .interrupted("clear_queue lost"))
        #expect(state.submission == .unknownOutcome("clear_queue lost"))
        #expect(state.lastError == "clear_queue lost")
    }

    @Test("Successful fork restores text to empty draft or pendingPrefill when dirty")
    func forkRestoresTextToDraftOrPrefill() {
        let gen = WorkerGeneration(rawValue: 1)
        var emptyDraftState = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready,
            draftText: ""
        )

        let forkResponse = PiRPCResponse(
            id: "fk-1",
            command: "fork",
            success: true,
            data: .object([
                "text": .string("original prompt"),
                "cancelled": .bool(false)
            ])
        )
        let emptyEffects = SessionReducer.reduce(
            state: &emptyDraftState,
            action: .commandResponse(
                generation: gen,
                command: .fork(entryId: "entry-1"),
                commandId: "fk-1",
                response: forkResponse
            )
        )
        #expect(emptyDraftState.draftText == "original prompt")
        #expect(emptyDraftState.pendingPrefill == nil)
        #expect(emptyEffects == [.refreshSessionState(generation: gen)])

        var dirtyDraftState = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready,
            draftText: "unsent user typing"
        )
        let dirtyEffects = SessionReducer.reduce(
            state: &dirtyDraftState,
            action: .commandResponse(
                generation: gen,
                command: .fork(entryId: "entry-1"),
                commandId: "fk-2",
                response: forkResponse
            )
        )
        #expect(dirtyDraftState.draftText == "unsent user typing")
        #expect(dirtyDraftState.pendingPrefill == "original prompt")
        #expect(dirtyEffects == [.refreshSessionState(generation: gen)])

        let cancelledResponse = PiRPCResponse(
            id: "fk-3",
            command: "fork",
            success: true,
            data: .object([
                "text": .string("ignored"),
                "cancelled": .bool(true)
            ])
        )
        let cancelledEffects = SessionReducer.reduce(
            state: &dirtyDraftState,
            action: .commandResponse(
                generation: gen,
                command: .fork(entryId: "entry-1"),
                commandId: "fk-3",
                response: cancelledResponse
            )
        )
        #expect(dirtyDraftState.draftText == "unsent user typing")
        #expect(dirtyDraftState.pendingPrefill == "original prompt")
        #expect(cancelledEffects.isEmpty)
    }

    @Test("runDirectShell rejects overlapping command while preserving active command and abort")
    func runDirectShellRejectsOverlappingCommand() {
        let gen = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready
        )

        let firstEffects = SessionReducer.reduce(
            state: &state,
            action: .runDirectShell(command: "sleep 5", excludeFromContext: false, commandId: "sh-1")
        )
        #expect(firstEffects == [
            .sendCommand(generation: gen, id: "sh-1", command: .bash(command: "sleep 5", excludeFromContext: false))
        ])
        #expect(state.directShellCommandId == "sh-1")

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .bashExecutionUpdate(id: "sh-1", delta: "running...\n"))
        )
        #expect(state.directShellOutput == "running...\n")

        let secondEffects = SessionReducer.reduce(
            state: &state,
            action: .runDirectShell(command: "ls", excludeFromContext: true, commandId: "sh-2")
        )
        #expect(secondEffects.isEmpty)
        #expect(state.submission == .rejected("A shell command is already running."))
        #expect(state.directShellCommandId == "sh-1")
        #expect(state.directShellOutput == "running...\n")

        let abortEffects = SessionReducer.reduce(
            state: &state,
            action: .abortDirectShell(commandId: "abort-1")
        )
        #expect(abortEffects == [
            .sendCommand(generation: gen, id: "abort-1", command: .abortBash)
        ])
    }

    @Test("entry_appended reconciles immediately when idle and defers when working or reconciling")
    func entryAppendedImmediateWhenIdleAndDeferredWhenBusy() {
        let gen = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready,
            lastAppendedEntryId: "entry-10"
        )

        let idleEffects = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .entryAppended(entry: .object([
                    "type": .string("custom_message"),
                    "id": .string("entry-11"),
                    "parentId": .string("entry-10"),
                    "customType": .string("note"),
                    "content": .string("hello"),
                    "display": .bool(true)
                ]))
            )
        )
        #expect(idleEffects == [
            .reconcileEntries(generation: gen, sinceEntryId: "entry-10")
        ])
        #expect(state.lastAppendedEntryId == "entry-10")
        #expect(state.isReconcilingHistory == true)
        #expect(state.needsDeferredReconciliation == false)

        state.isReconcilingHistory = false
        state.runPhase = .working
        let busyEffects = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .entryAppended(entry: .object([
                    "type": .string("custom_message"),
                    "id": .string("entry-12"),
                    "parentId": .string("entry-11"),
                    "customType": .string("note"),
                    "content": .string("world"),
                    "display": .bool(true)
                ]))
            )
        )
        #expect(busyEffects.isEmpty)
        #expect(state.lastAppendedEntryId == "entry-10")
        #expect(state.needsDeferredReconciliation == true)

        let settledEffects = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: gen, event: .agentSettled(aborted: false))
        )
        #expect(settledEffects == [
            .reconcileEntries(generation: gen, sinceEntryId: "entry-10"),
            .refreshSessionState(generation: gen)
        ])
        #expect(state.needsDeferredReconciliation == false)
        #expect(state.isReconcilingHistory == true)

        state.isReconcilingHistory = false
        state.needsDeferredReconciliation = true
        let getStateResponse = PiRPCResponse(
            id: "gs-1",
            command: "get_state",
            success: true,
            data: .object([
                "thinkingLevel": .string("medium"),
                "isStreaming": .bool(false),
                "isCompacting": .bool(false),
                "steeringMode": .string("one-at-a-time"),
                "followUpMode": .string("all"),
                "sessionFile": .string("/tmp/sess-1.jsonl"),
                "sessionId": .string("sess-1"),
                "autoCompactionEnabled": .bool(true),
                "messageCount": .number(2),
                "pendingMessageCount": .number(0)
            ])
        )
        let getStateEffects = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: gen, command: .getState, commandId: "gs-1", response: getStateResponse)
        )
        #expect(getStateEffects == [
            .reconcileEntries(generation: gen, sinceEntryId: "entry-10")
        ])
        #expect(state.needsDeferredReconciliation == false)
        #expect(state.isReconcilingHistory == true)
    }

    @Test("Tool execution events assign monotonic sequence and preserve parentToolCallId and arguments")
    func toolExecutionAssignsMonotonicSequenceAndPreservesFields() {
        let gen = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: gen,
            sessionId: "sess-1",
            workerPhase: .ready
        )

        let firstArgs: JSONValue = .object(["code": .string("read('a.swift')")])
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .toolExecutionStart(
                    toolCallId: "tc-10",
                    toolName: "codemode",
                    args: firstArgs,
                    parentToolCallId: nil
                )
            )
        )
        let nestedArgs: JSONValue = .object(["path": .string("a.swift")])
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .toolExecutionStart(
                    toolCallId: "tc-10/2",
                    toolName: "read",
                    args: nestedArgs,
                    parentToolCallId: "tc-10"
                )
            )
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .toolExecutionUpdate(
                    toolCallId: "tc-10/10",
                    toolName: "grep",
                    args: .object(["pattern": .string("foo")]),
                    partialResult: .string("line 1"),
                    parentToolCallId: "tc-10"
                )
            )
        )

        #expect(state.nextToolSequence == 3)
        #expect(state.tools["tc-10"]?.sequence == 0)
        #expect(state.tools["tc-10"]?.arguments == firstArgs)
        #expect(state.tools["tc-10"]?.parentToolCallId == nil)

        #expect(state.tools["tc-10/2"]?.sequence == 1)
        #expect(state.tools["tc-10/2"]?.arguments == nestedArgs)
        #expect(state.tools["tc-10/2"]?.parentToolCallId == "tc-10")

        #expect(state.tools["tc-10/10"]?.sequence == 2)
        #expect(state.tools["tc-10/10"]?.parentToolCallId == "tc-10")

        let expectedSummary = state.tools["tc-10/2"]?.argsSummary
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .toolExecutionUpdate(
                    toolCallId: "tc-10/2",
                    toolName: "read",
                    args: .object(["path": .string("ignored.swift")]),
                    partialResult: .string("partial"),
                    parentToolCallId: "other-parent"
                )
            )
        )
        #expect(state.tools["tc-10/2"]?.sequence == 1)
        #expect(state.tools["tc-10/2"]?.parentToolCallId == "tc-10")
        #expect(state.tools["tc-10/2"]?.argsSummary == expectedSummary)
        #expect(state.tools["tc-10/2"]?.arguments == nestedArgs)
        #expect(state.tools["tc-10/2"]?.output == "partial")
        #expect(state.tools["tc-10/2"]?.isActive == true)

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: gen,
                event: .toolExecutionEnd(
                    toolCallId: "tc-10/2",
                    toolName: "read",
                    result: .string("final content"),
                    isError: false,
                    durationMs: 12.5,
                    parentToolCallId: "other-parent"
                )
            )
        )
        #expect(state.tools["tc-10/2"]?.sequence == 1)
        #expect(state.tools["tc-10/2"]?.parentToolCallId == "tc-10")
        #expect(state.tools["tc-10/2"]?.argsSummary == expectedSummary)
        #expect(state.tools["tc-10/2"]?.arguments == nestedArgs)
        #expect(state.tools["tc-10/2"]?.output == "final content")
        #expect(state.tools["tc-10/2"]?.isActive == false)
        #expect(state.tools["tc-10/2"]?.durationMs == 12.5)
        #expect(state.nextToolSequence == 3)
    }
}
