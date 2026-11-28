import Darwin
import Foundation
import RedEyeKit
import Testing

@Suite("Streaming Benchmark & Behavioral Gate Tests")
struct StreamingBenchmarkTests {
    @Test("Reducer microbenchmark: 10,000-row conversation hydrates and replays 1,000 text deltas under 50ms p95 with zero duplicates")
    func streaming10000RowsReplayAndSettlementLatency() throws {
        let generation = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: generation,
            sessionId: "bench-session",
            workerPhase: .ready
        )

        var entries: [JSONValue] = []
        entries.reserveCapacity(10_000)
        var previousId: String?
        for index in 1...10_000 {
            let entryId = "e-\(index)"
            let role = index % 2 == 1 ? "user" : "assistant"
            entries.append(Self.makeMessageEntry(
                id: entryId,
                parentId: previousId,
                role: role,
                text: "Message \(index)"
            ))
            previousId = entryId
        }

        let initialResponse = PiRPCResponse(
            id: "ge-initial",
            command: "get_entries",
            success: true,
            data: .object([
                "entries": .array(entries),
                "leafId": .string("e-10000")
            ])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(
                generation: generation,
                command: .getEntries(since: nil),
                commandId: "ge-initial",
                response: initialResponse
            )
        )
        #expect(state.authoritativeRows.count == 10_000)
        #expect(state.timelineRows.count == 10_000)

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: generation, event: .agentStart)
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: generation,
                event: .messageStart(message: .object(["role": .string("assistant")]))
            )
        )

        let deltaCount = 1_000
        var deltaEvents: [PiRPCEvent] = []
        deltaEvents.reserveCapacity(deltaCount)
        var expectedText = ""
        expectedText.reserveCapacity(deltaCount * 8)
        for index in 0..<deltaCount {
            let chunk = "t\(index % 10) "
            expectedText += chunk
            deltaEvents.append(try Self.decodeTextDelta(chunk))
        }

        let clock = ContinuousClock()
        var latenciesMs: [Double] = []
        latenciesMs.reserveCapacity(deltaCount)
        for event in deltaEvents {
            let start = clock.now
            _ = SessionReducer.reduce(
                state: &state,
                action: .rpcEvent(generation: generation, event: event)
            )
            let elapsed = clock.now - start
            let ms = Double(elapsed.components.seconds) * 1_000.0
                + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
            latenciesMs.append(ms)
        }

        #expect(state.streamingOverlay.rows.count == 1)
        #expect(Self.assistantText(in: state.streamingOverlay.rows.last) == expectedText)
        #expect(state.timelineRows.count == 10_001)
        #expect(Self.assistantText(in: state.timelineRows.last) == expectedText)

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: generation,
                event: .toolExecutionStart(
                    toolCallId: "tc-bench",
                    toolName: "read",
                    args: .object(["path": .string("Package.swift")]),
                    parentToolCallId: nil
                )
            )
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: generation,
                event: .toolExecutionUpdate(
                    toolCallId: "tc-bench",
                    toolName: "read",
                    args: .object([:]),
                    partialResult: .string("partial"),
                    parentToolCallId: nil
                )
            )
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: generation,
                event: .toolExecutionEnd(
                    toolCallId: "tc-bench",
                    toolName: "read",
                    result: .string("done"),
                    isError: false,
                    durationMs: 1.5,
                    parentToolCallId: nil
                )
            )
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: generation,
                event: .messageEnd(message: .object([
                    "role": .string("assistant"),
                    "content": .array([.object(["type": .string("text"), "text": .string(expectedText)])])
                ]))
            )
        )
        let settledEffects = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(generation: generation, event: .agentSettled(aborted: false))
        )
        #expect(settledEffects.contains(.reconcileEntries(generation: generation, sinceEntryId: "e-10000")))

        let incrementalResponse = PiRPCResponse(
            id: "ge-settled",
            command: "get_entries",
            success: true,
            data: .object([
                "entries": .array([
                    Self.makeMessageEntry(
                        id: "e-10001",
                        parentId: "e-10000",
                        role: "assistant",
                        text: expectedText
                    )
                ]),
                "leafId": .string("e-10001")
            ])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(
                generation: generation,
                command: .getEntries(since: "e-10000"),
                commandId: "ge-settled",
                response: incrementalResponse
            )
        )

        let p50 = try #require(PerformanceBudgets.p50(latenciesMs))
        let p95 = try #require(PerformanceBudgets.p95(latenciesMs))
        print(String(
            format: "REDUCER_STREAMING_MICROBENCHMARK rows=10000 deltas=1000 reducer_p50_ms=%.4f reducer_p95_ms=%.4f budget_ms=%.1f",
            p50,
            p95,
            PerformanceBudgets.maxStreamingEventToPaintP95Ms
        ))

        #expect(p95 < PerformanceBudgets.maxStreamingEventToPaintP95Ms)
        #expect(state.timelineRows.count == 10_001)
        #expect(Set(state.timelineRows.map(\.id)).count == state.timelineRows.count)
        #expect(Self.assistantText(in: state.timelineRows.last) == expectedText)
    }

    @MainActor
    @Test("Hidden session produces identical final text while updating sidebar status without being displayed")
    func hiddenSessionConsistencyMatchesVisibleSession() async throws {
        let workerA = BenchmarkMockWorker(generation: 1, sessionId: "sess-a", sessionFile: URL(fileURLWithPath: "/tmp/sess-a.jsonl"))
        let workerB = BenchmarkMockWorker(generation: 2, sessionId: "sess-b", sessionFile: URL(fileURLWithPath: "/tmp/sess-b.jsonl"))
        let handleA = SessionHandle()
        let handleB = SessionHandle()
        let registry = SessionRegistry(
            parkingPolicy: WorkerParkingPolicy(idleGracePeriod: .seconds(300)),
            workerFactory: { directory, _ in
                if directory.lastPathComponent == "ws-a" {
                    return workerA
                }
                return workerB
            }
        )

        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let wsA = root.appending(path: "ws-a")
        let wsB = root.appending(path: "ws-b")
        try FileManager.default.createDirectory(at: wsA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: wsB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let coordA = registry.coordinator(for: handleA, workingDirectory: wsA)
        let coordB = registry.coordinator(for: handleB, workingDirectory: wsB)
        registry.selectSession(handleA)

        coordA.draftText = "Prompt A"
        coordA.submitDraft()
        try await Self.eventually { await workerA.promptCount == 1 }

        coordB.draftText = "Prompt B"
        coordB.submitDraft()
        try await Self.eventually { await workerB.promptCount == 1 }

        registry.selectSession(handleA)
        #expect(registry.displayedHandles == [handleA])
        #expect(!registry.displayedHandles.contains(handleB))

        let deltaCount = 200
        var expectedText = ""
        var deltaEvents: [PiRPCEvent] = []
        for index in 0..<deltaCount {
            let chunk = "w\(index % 10) "
            expectedText += chunk
            deltaEvents.append(try Self.decodeTextDelta(chunk))
        }

        let settledEntryA = Self.makeMessageEntry(id: "ea-1", parentId: nil, role: "assistant", text: expectedText)
        let settledEntryB = Self.makeMessageEntry(id: "eb-1", parentId: nil, role: "assistant", text: expectedText)
        await workerA.setEntries([settledEntryA], leafId: "ea-1")
        await workerB.setEntries([settledEntryB], leafId: "eb-1")

        await workerA.emit(.agentStart)
        await workerB.emit(.agentStart)
        await workerA.emit(.messageStart(message: .object(["role": .string("assistant")])))
        await workerB.emit(.messageStart(message: .object(["role": .string("assistant")])))

        try await Self.eventually {
            coordB.state.sidebarStatus == .working && !registry.displayedHandles.contains(handleB)
        }

        for event in deltaEvents {
            await workerA.emit(event)
            await workerB.emit(event)
        }

        try await Self.eventually {
            Self.assistantText(in: coordA.state.streamingOverlay.rows.last) == expectedText
                && Self.assistantText(in: coordB.state.streamingOverlay.rows.last) == expectedText
        }
        #expect(Self.assistantText(in: coordA.state.streamingOverlay.rows.last) == expectedText)
        #expect(Self.assistantText(in: coordB.state.streamingOverlay.rows.last) == expectedText)
        #expect(Self.assistantText(in: coordA.state.timelineRows.last) == expectedText)
        #expect(Self.assistantText(in: coordB.state.timelineRows.last) == expectedText)

        let finalMessage = JSONValue.object([
            "role": .string("assistant"),
            "content": .array([.object(["type": .string("text"), "text": .string(expectedText)])])
        ])
        await workerA.emit(.messageEnd(message: finalMessage))
        await workerB.emit(.messageEnd(message: finalMessage))
        await workerA.emit(.agentSettled(aborted: false))
        await workerB.emit(.agentSettled(aborted: false))

        try await Self.eventually {
            coordA.state.authoritativeRows.count == 1
                && coordB.state.authoritativeRows.count == 1
                && coordA.state.runPhase == .idle
                && coordB.state.runPhase == .idle
        }

        #expect(Self.assistantText(in: coordA.state.timelineRows.last) == expectedText)
        #expect(Self.assistantText(in: coordB.state.timelineRows.last) == expectedText)
        #expect(coordB.state.sidebarStatus == .ready)
        #expect(Set(coordA.state.timelineRows.map(\.id)).count == coordA.state.timelineRows.count)
        #expect(Set(coordB.state.timelineRows.map(\.id)).count == coordB.state.timelineRows.count)

        await registry.shutdownAllWorkers()
    }

    @Test("Extension-only handled prompt creates zero phantom assistant messages")
    func behavioralGateExtensionHandledCreatesZeroPhantomAssistantMessages() {
        let generation = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: generation,
            sessionId: "gate-handled",
            workerPhase: .ready
        )

        _ = SessionReducer.reduce(
            state: &state,
            action: .submit(message: "/rpc-input", images: [], streamingBehavior: nil, commandId: "cmd-handled")
        )
        let response = PiRPCResponse(
            id: "cmd-handled",
            command: "prompt",
            success: true,
            data: .object(["disposition": .string("handled")])
        )
        let effects = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(
                generation: generation,
                command: .prompt(message: "/rpc-input", images: nil, streamingBehavior: nil),
                commandId: "cmd-handled",
                response: response
            )
        )

        #expect(state.submission == .accepted(.handled))
        #expect(state.runPhase == .idle)
        #expect(state.sidebarStatus == .ready)
        #expect(effects == [.refreshSessionState(generation: generation)])
        #expect(state.timelineRows.filter { $0.role == .assistant }.isEmpty)
    }

    @Test("Concurrent parallel tool calls join results by toolCallId")
    func behavioralGateConcurrentParallelToolCallsJoinedByToolCallId() {
        let generation = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: generation,
            sessionId: "gate-tools",
            workerPhase: .ready
        )

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: generation,
                event: .toolExecutionStart(
                    toolCallId: "tc-1",
                    toolName: "read",
                    args: .object(["path": .string("A.swift")]),
                    parentToolCallId: nil
                )
            )
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: generation,
                event: .toolExecutionStart(
                    toolCallId: "tc-2",
                    toolName: "grep",
                    args: .object(["pattern": .string("Session")]),
                    parentToolCallId: nil
                )
            )
        )
        #expect(state.tools["tc-1"]?.isActive == true)
        #expect(state.tools["tc-2"]?.isActive == true)

        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: generation,
                event: .toolExecutionUpdate(
                    toolCallId: "tc-2",
                    toolName: "grep",
                    args: .object([:]),
                    partialResult: .string("match-1"),
                    parentToolCallId: nil
                )
            )
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: generation,
                event: .toolExecutionUpdate(
                    toolCallId: "tc-1",
                    toolName: "read",
                    args: .object([:]),
                    partialResult: .string("line-1"),
                    parentToolCallId: nil
                )
            )
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: generation,
                event: .toolExecutionEnd(
                    toolCallId: "tc-2",
                    toolName: "grep",
                    result: .string("match-1\nmatch-2"),
                    isError: false,
                    durationMs: 12.0,
                    parentToolCallId: nil
                )
            )
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .rpcEvent(
                generation: generation,
                event: .toolExecutionEnd(
                    toolCallId: "tc-1",
                    toolName: "read",
                    result: .string("line-1\nline-2"),
                    isError: false,
                    durationMs: 8.5,
                    parentToolCallId: nil
                )
            )
        )

        #expect(state.tools["tc-1"]?.isActive == false)
        #expect(state.tools["tc-1"]?.output == "line-1\nline-2")
        #expect(state.tools["tc-1"]?.durationMs == 8.5)
        #expect(state.tools["tc-2"]?.isActive == false)
        #expect(state.tools["tc-2"]?.output == "match-1\nmatch-2")
        #expect(state.tools["tc-2"]?.durationMs == 12.0)
        #expect(state.sidebarStatus == .ready)
    }

    @MainActor
    @Test("Retry and compaction lifecycle keep draft editable")
    func behavioralGateRetryAndCompactionKeepDraftEditable() async throws {
        let worker = BenchmarkMockWorker(generation: 1, sessionId: "gate-retry", sessionFile: URL(fileURLWithPath: "/tmp/gate-retry.jsonl"))
        let session = SessionCoordinator { _, _ in worker }
        let workspace = FileManager.default.temporaryDirectory
        session.chooseWorkspace(workspace)

        session.draftText = "Initial prompt"
        session.submitDraft()
        try await Self.eventually { await worker.promptCount == 1 }

        session.draftText = "My unsent draft"
        await worker.emit(.agentStart)
        await worker.emit(.autoRetryStart(attempt: 1, maxAttempts: 3, delayMs: 500, errorMessage: "rate limit"))
        try await Self.eventually {
            if case .retrying = session.state.runPhase { return true }
            return false
        }
        #expect(session.state.sidebarStatus == .working)
        #expect(session.draftText == "My unsent draft")
        session.draftText = "Edited during retry"
        #expect(session.draftText == "Edited during retry")

        await worker.emit(.autoRetryEnd(success: true, attempt: 1, finalError: nil))
        await worker.emit(.compactionStart(reason: .threshold))
        try await Self.eventually {
            session.state.runPhase == .compacting(reason: "threshold")
        }
        #expect(session.state.sidebarStatus == .working)
        session.draftText = "Edited during compaction"
        #expect(session.draftText == "Edited during compaction")

        await worker.emit(.compactionEnd(reason: .threshold, result: nil, aborted: false, willRetry: false, errorMessage: nil))
        await worker.emit(.agentSettled(aborted: false))
        try await Self.eventually { session.state.runPhase == .idle }
        #expect(session.draftText == "Edited during compaction")

        await session.shutdown()
    }

    @Test("Two sibling branches project only the active parentId chain")
    func behavioralGateTwoSiblingBranchesProjectActiveParentIdChainOnly() {
        let generation = WorkerGeneration(rawValue: 1)
        var state = SessionState(
            handle: SessionHandle(),
            generation: generation,
            sessionId: "gate-branches",
            workerPhase: .ready
        )

        let entries: [JSONValue] = [
            Self.makeMessageEntry(id: "e1", parentId: nil, role: "user", text: "Root"),
            Self.makeMessageEntry(id: "e2-a", parentId: "e1", role: "assistant", text: "Branch A1"),
            Self.makeMessageEntry(id: "e3-a", parentId: "e2-a", role: "user", text: "Branch A2"),
            Self.makeMessageEntry(id: "e2-b", parentId: "e1", role: "assistant", text: "Branch B1"),
            Self.makeMessageEntry(id: "e3-b", parentId: "e2-b", role: "user", text: "Branch B2")
        ]

        let branchBResponse = PiRPCResponse(
            id: "ge-b",
            command: "get_entries",
            success: true,
            data: .object(["entries": .array(entries), "leafId": .string("e3-b")])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: generation, command: .getEntries(since: nil), commandId: "ge-b", response: branchBResponse)
        )
        #expect(state.timelineRows.map(\.id) == [.entry("e1"), .entry("e2-b"), .entry("e3-b")])

        let branchAResponse = PiRPCResponse(
            id: "ge-a",
            command: "get_entries",
            success: true,
            data: .object(["entries": .array(entries), "leafId": .string("e3-a")])
        )
        _ = SessionReducer.reduce(
            state: &state,
            action: .commandResponse(generation: generation, command: .getEntries(since: nil), commandId: "ge-a", response: branchAResponse)
        )
        #expect(state.timelineRows.map(\.id) == [.entry("e1"), .entry("e2-a"), .entry("e3-a")])
    }

    @MainActor
    @Test("Large-history recordTooLarge fallback sets historyTruncated without looping")
    func behavioralGateOversizeHistorySetsTruncatedWithoutLooping() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionFile = root.appending(path: "oversize.jsonl")
        try Data("{}".utf8).write(to: sessionFile)

        let worker = BenchmarkMockWorker(generation: 1, sessionId: "gate-oversize", sessionFile: sessionFile)
        await worker.setHoldGetEntries(true)
        let session = SessionCoordinator { _, _ in worker }

        session.resumeSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        try await Self.eventually {
            await worker.getEntriesCount == 1 && session.state.pendingReconciliationCommandId != nil
        }

        await worker.emitFramingError(.recordTooLarge(byteCount: 20_000_000, limit: JSONLFramer.defaultMaxRecordBytes))
        try await Self.eventually {
            session.state.historyTruncated && session.state.historyOversizeBlocked
        }

        await worker.emit(.agentSettled(aborted: false))
        try await Task.sleep(for: .milliseconds(50))
        #expect(await worker.getEntriesCount == 1)
        #expect(session.state.historyTruncated)

        await session.shutdown()
    }

    @MainActor
    @Test(
        "Real-model openai/gpt-6-luna E2E streams, persists, reopens without duplicates, and leaves zero processes",
        .enabled(if: ProcessInfo.processInfo.environment["REDEYE_REAL_MODEL_TEST"] == "1"),
        .timeLimit(.minutes(2))
    )
    func realModelGpt6LunaEndToEnd() async throws {
        let executable = try await PiExecutableResolver().resolve()
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        let sessionsDir = root.appending(path: "sessions")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var children: [Int32] = []
        let factory: SessionCoordinator.WorkerFactory = { directory, mode in
            let worker = try PiRPCWorker(options: PiWorkerLaunchOptions(
                executableURL: executable.executableURL,
                workingDirectoryURL: directory,
                sessionMode: mode,
                trustOverride: .noApprove,
                offline: false,
                model: "gpt-6-luna",
                provider: "openai",
                extraFlags: [
                    "--session-dir", sessionsDir.path,
                    "--no-context-files",
                    "--no-extensions",
                    "--no-skills",
                    "--no-prompt-templates",
                    "--no-themes",
                    "--no-tools"
                ]
            ))
            children.append(worker.processIdentifier)
            return worker
        }

        let initial = SessionCoordinator(workerFactory: factory)
        let reopened = SessionCoordinator(workerFactory: factory)
        do {
            initial.chooseWorkspace(workspace)
            initial.draftText = "Reply with exactly: RED_EYE_LUNA_OK"
            initial.submitDraft()

            try await Self.eventually(timeout: .seconds(90)) {
                if initial.state.lastError != nil {
                    return true
                }
                return !initial.isRunActive
                    && initial.state.workerPhase == .ready
                    && initial.state.authoritativeRows.contains {
                        Self.assistantText(in: $0)?.contains("RED_EYE_LUNA_OK") == true
                    }
            }
            if let lastError = initial.state.lastError {
                Issue.record("initial.state.lastError: \(lastError)")
            }
            try #require(initial.state.lastError == nil)

            let sessionFile = try #require(initial.state.sessionFile)
            let initialGeneration = initial.state.generation
            await initial.shutdown()

            reopened.resumeSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
            try await Self.eventually(timeout: .seconds(30)) {
                if reopened.state.lastError != nil {
                    return true
                }
                return reopened.state.workerPhase == .ready
                    && reopened.state.authoritativeRows.contains(where: { $0.role == .user })
                    && reopened.state.authoritativeRows.contains {
                        Self.assistantText(in: $0)?.contains("RED_EYE_LUNA_OK") == true
                    }
            }
            if let lastError = reopened.state.lastError {
                Issue.record("reopened.state.lastError: \(lastError)")
            }
            try #require(reopened.state.lastError == nil)

            #expect(reopened.state.generation != initialGeneration)
            let rows = reopened.state.timelineRows
            #expect(rows.filter { $0.role == .user }.count == 1)
            #expect(rows.filter { Self.assistantText(in: $0)?.contains("RED_EYE_LUNA_OK") == true }.count == 1)
            #expect(Set(rows.map(\.id)).count == rows.count)
        } catch {
            if let lastError = initial.state.lastError {
                Issue.record("initial.state.lastError: \(lastError)")
            }
            if let lastError = reopened.state.lastError {
                Issue.record("reopened.state.lastError: \(lastError)")
            }
            await initial.shutdown()
            await reopened.shutdown()
            throw error
        }

        await reopened.shutdown()
        #expect(children.count == 2)
        for child in children {
            #expect(kill(child, 0) == -1 && errno == ESRCH)
        }
    }

    private static func makeMessageEntry(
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

    private static func decodeTextDelta(_ text: String) throws -> PiRPCEvent {
        let payload: JSONValue = .object([
            "type": .string("message_update"),
            "assistantMessageEvent": .object([
                "type": .string("text_delta"),
                "contentIndex": .number(0),
                "delta": .string(text)
            ])
        ])
        let record = try PiRPCInboundRecord.decode(data: JSONEncoder().encode(payload))
        guard case let .event(event) = record else {
            throw CancellationError()
        }
        return event
    }

    private static func assistantText(in row: TimelineRow?) -> String? {
        guard let row, case let .assistant(blocks, _, _, _) = row.content else {
            return nil
        }
        return blocks.compactMap { block -> String? in
            guard case let .text(_, text) = block else { return nil }
            return text
        }.joined()
    }

    @MainActor
    private static func eventually(
        timeout: Duration = .seconds(8),
        _ predicate: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !(await predicate()) {
            try #require(ContinuousClock.now < deadline, "Timed out waiting for condition")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private actor BenchmarkMockWorker: PiRPCWorkerClient {
    nonisolated let generation: WorkerGeneration
    nonisolated let events: AsyncStream<PiRPCWorkerEvent>
    private let stream: AsyncStream<PiRPCWorkerEvent>.Continuation
    private let sessionId: String
    private let sessionFile: URL
    private var entries: [JSONValue] = []
    private var leafId: String?
    private var holdGetEntries = false
    private var heldGetEntriesContinuation: CheckedContinuation<PiRPCResponse, Error>?
    private(set) var promptCount = 0
    private(set) var getEntriesCount = 0

    init(generation: UInt64, sessionId: String, sessionFile: URL) {
        self.generation = WorkerGeneration(rawValue: generation)
        self.sessionId = sessionId
        self.sessionFile = sessionFile
        (events, stream) = AsyncStream.makeStream()
    }

    func setEntries(_ entries: [JSONValue], leafId: String?) {
        self.entries = entries
        self.leafId = leafId
    }

    func setHoldGetEntries(_ hold: Bool) {
        holdGetEntries = hold
    }

    func send(_ command: PiRPCCommand, timeout: Duration?) async throws -> PiRPCResponse {
        switch command {
        case .getState:
            return PiRPCResponse(success: true, data: .object([
                "sessionId": .string(sessionId),
                "sessionFile": .string(sessionFile.path),
                "thinkingLevel": .string("off"),
                "isStreaming": .bool(false),
                "isCompacting": .bool(false),
                "autoCompactionEnabled": .bool(true),
                "steeringMode": .string("one-at-a-time"),
                "followUpMode": .string("one-at-a-time"),
                "messageCount": .number(0),
                "pendingMessageCount": .number(0)
            ]))
        case .getEntries:
            getEntriesCount += 1
            if holdGetEntries {
                return try await withCheckedThrowingContinuation { continuation in
                    heldGetEntriesContinuation = continuation
                }
            }
            return PiRPCResponse(success: true, data: .object([
                "entries": .array(entries),
                "leafId": leafId.map(JSONValue.string) ?? .null
            ]))
        case .prompt:
            promptCount += 1
            return PiRPCResponse(success: true, data: .object(["disposition": .string("started")]))
        default:
            return PiRPCResponse(success: true, data: .object([:]))
        }
    }

    func sendExtensionUIResponse(_ response: ExtensionUIResponse) async throws {}

    func emit(_ event: PiRPCEvent) {
        stream.yield(.inbound(.event(event)))
    }

    func emitFramingError(_ error: JSONLFramerError) {
        stream.yield(.framingError(error))
    }

    func shutdown() async {
        heldGetEntriesContinuation?.resume(throwing: CancellationError())
        heldGetEntriesContinuation = nil
        stream.finish()
    }
}
