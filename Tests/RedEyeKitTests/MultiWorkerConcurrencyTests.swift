import Darwin
import Foundation
@testable import RedEyeKit
import Testing

@MainActor
struct MultiWorkerConcurrencyTests {
    @Test func backgroundRunContinuesWhileAnotherWorkerNeedsInput() async throws {
        try await withWorkers { registry, workers, directory in
            let a = registry.openSavedSession(sessionFile: workers[0].file, workingDirectory: directory)
            try await ready(a)
            await workers[0].emit(.agentStart)
            await workers[0].emit(.toolExecutionStart(toolCallId: "read", toolName: "read", args: .object([:]), parentToolCallId: nil))
            await workers[0].emit(try delta("first"))
            try await eventually { a.state.tools["read"]?.isActive == true }

            let b = registry.openSavedSession(sessionFile: workers[1].file, workingDirectory: directory)
            try await ready(b)
            await registry.handleMemoryPressure()
            #expect(a.state.workerPhase == .ready)
            let request = ExtensionUIRequest.select(id: "select", title: "Continue?", options: ["yes"], timeout: nil)
            await workers[1].publish(.inbound(.extensionUIRequest(request)))
            try await eventually { !b.state.blockingDialogs.isEmpty }
            registry.selectSession(a.state.handle)
            #expect(registry.nextSessionNeedingInput(excluding: a.state.handle) == .init(next: b.state.handle, count: 1))
            await registry.handleMemoryPressure()
            #expect(b.state.workerPhase == .ready)
            registry.selectSession(b.state.handle)
            let dialog = try #require(b.state.blockingDialogs.first)
            b.answerDialog(dialog.id, response: .value(id: request.id, value: "yes"))
            await workers[0].emit(try delta(" second"))
            registry.selectSession(a.state.handle)
            try await eventually {
                guard case let .assistant(blocks, streaming, _, _) = a.state.timelineRows.last?.content,
                      case let .text(_, text) = blocks.first else { return false }
                return streaming && text == "first second"
            }
            try await eventually { await workers[1].answers == [.value(id: request.id, value: "yes")] }
            #expect(await workers[0].answers.isEmpty)
            #expect(a.state.tools["read"]?.isActive == true)
            #expect(registry.nextSessionNeedingInput(excluding: a.state.handle).count == 0)
        }
    }

    @Test func backgroundIdleGraceRestartsAfterSelectionAndReleasesHistory() async throws {
        try await withWorkers(grace: .milliseconds(100)) { registry, workers, directory in
            let session = registry.openSavedSession(sessionFile: workers[0].file, workingDirectory: directory)
            try await ready(session)
            session.draftText = "Keep my draft"
            let other = registry.coordinator(for: SessionHandle())
            registry.selectSession(other.state.handle)
            registry.selectSession(session.state.handle)
            try await Task.sleep(for: .milliseconds(150))
            #expect(session.state.workerPhase == .ready)
            registry.selectSession(other.state.handle)
            try await eventually { session.state.workerPhase == .dormant }
            #expect(await workers[0].didStop)
            #expect(await !workers[1].wasStarted)
            #expect(session.state.timelineRows.isEmpty)
            #expect(session.state.entriesById.isEmpty)
            #expect(session.state.sessionFile == workers[0].file)
            #expect(session.state.sessionName == "Saved")
            #expect(session.state.workingDirectory == directory)
            #expect(session.draftText == "Keep my draft")
        }
    }

    @Test func memoryPressureHonorsKeepLiveEphemeralAndQueuedWork() async throws {
        try await withWorkers { registry, workers, directory in
            let saved = registry.openSavedSession(sessionFile: workers[0].file, workingDirectory: directory)
            try await ready(saved)
            saved.keepLive = true
            let ephemeral = registry.coordinator(for: SessionHandle(), workingDirectory: directory, draftText: "Hello")
            ephemeral.submitDraft()
            try await eventually { ephemeral.state.submission == .accepted(.handled) }
            registry.setDisplayedSessions([])
            await registry.handleMemoryPressure()
            #expect(saved.state.workerPhase == .ready)
            #expect(ephemeral.state.workerPhase == .ready && ephemeral.state.sessionFile == nil)
            await workers[0].emit(.queueUpdate(steering: ["queued"], followUp: []))
            try await eventually { saved.state.queue.steering == ["queued"] }
            saved.keepLive = false
            await registry.handleMemoryPressure()
            #expect(saved.state.workerPhase == .ready)
            await workers[0].emit(.queueUpdate(steering: [], followUp: []))
            try await eventually { saved.state.queue.steering.isEmpty }
            await registry.handleMemoryPressure()
            #expect(saved.state.workerPhase == .dormant)
            #expect(ephemeral.state.workerPhase == .ready)
        }
    }

    @Test func acceptedPromptIsNotParkedBeforeRunEventsArrive() async throws {
        try await withWorkers { registry, workers, directory in
            let session = registry.openSavedSession(sessionFile: workers[0].file, workingDirectory: directory)
            try await ready(session)
            session.draftText = "Start delayed run"
            session.submitDraft()
            try await eventually { session.state.submission == .accepted(.started) }
            registry.setDisplayedSessions([])
            await registry.handleMemoryPressure()
            #expect(session.state.workerPhase == .ready)
            #expect(registry.quitConfirmationSummary().activeRuns == 1)
            await workers[0].emit(.agentStart)
            await workers[0].emit(.agentSettled(aborted: false))
            try await eventually { !session.isRunActive && !session.state.isReconcilingHistory }
            await registry.handleMemoryPressure()
            #expect(session.state.workerPhase == .dormant)
        }
    }

    @Test func pendingInspectionPreventsParkingUntilItsReceipt() async throws {
        try await withWorkers { registry, workers, directory in
            let session = registry.openSavedSession(sessionFile: workers[0].file, workingDirectory: directory)
            try await ready(session)
            let worker = workers[0]
            await worker.holdMessages()
            let pending = Task { try await session.loadCurrentMessages() }
            do {
                try await eventually { await worker.commands.contains(.getMessages) }
                registry.setDisplayedSessions([])
                await registry.handleMemoryPressure()
                #expect(session.state.workerPhase == .ready)
                await worker.releaseMessages()
                #expect(try await pending.value.first?["content"]?.stringValue == "Agent context")
            } catch {
                await worker.releaseMessages()
                _ = await pending.result
                throw error
            }
            await registry.handleMemoryPressure()
            #expect(session.state.workerPhase == .dormant)
        }
    }

    @Test func explicitResumeReleasesIdlePreviousWorkerBeforeLaunching() async throws {
        try await withWorkers { registry, workers, directory in
            let a = registry.openSavedSession(sessionFile: workers[0].file, workingDirectory: directory)
            try await ready(a)
            let b = registry.openSavedSession(sessionFile: workers[1].file, workingDirectory: directory)
            try await ready(b)
            #expect(a.state.workerPhase == .dormant)
            #expect(await workers[1].previousWasStoppedAtLaunch)
        }
    }

    @Test func workingTreeWarningResolvesSymlinksAndIncludesTools() async throws {
        try await withWorkers { registry, workers, directory in
            let real = directory.appending(path: "real", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
            let alias = directory.appending(path: "alias", directoryHint: .isDirectory)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
            let a = registry.openSavedSession(sessionFile: workers[0].file, workingDirectory: real)
            try await ready(a)
            let b = registry.coordinator(for: SessionHandle(), workingDirectory: alias)
            #expect(registry.sameWorkingTreeConflicts(for: b.state.handle, workingDirectory: alias).isEmpty)
            await workers[0].emit(.toolExecutionStart(toolCallId: "edit", toolName: "edit", args: .object([:]), parentToolCallId: nil))
            try await eventually { a.state.tools["edit"]?.isActive == true }
            let warning = try #require(registry.sameWorkingTreeConflicts(for: b.state.handle, workingDirectory: alias).first)
            #expect(warning.session == a.state.handle)
            #expect(warning.workingDirectory.path == real.path)
            #expect(registry.sameWorkingTreeConflicts(for: b.state.handle, workingDirectory: directory).isEmpty)
            #expect(registry.sameWorkingTreeConflicts(for: a.state.handle, workingDirectory: alias).isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1))) func installedPiQuitStopsBothChildrenAndCountsUnsentDrafts() async throws {
        let executable = try await PiExecutableResolver().resolve()
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var pids: [Int32] = []
        let registry = SessionRegistry { directory, mode in
            let worker = try PiRPCWorker(options: .init(
                executableURL: executable.executableURL, workingDirectoryURL: directory, sessionMode: mode,
                trustOverride: .noApprove, offline: true,
                extraFlags: offlineFlags(root) + ["--no-extensions"]
            ))
            pids.append(worker.processIdentifier)
            return worker
        }
        let a = registry.coordinator(for: SessionHandle(), workingDirectory: root, draftText: "!exec sleep 20")
        let b = registry.coordinator(for: SessionHandle(), workingDirectory: root, draftText: "!exec sleep 20")
        do {
            a.submitDraft()
            b.submitDraft()
            try await eventually { a.state.directShellCommandId != nil && b.state.directShellCommandId != nil }
            a.draftText = "Unsent draft"
            b.draftText = "   "
            #expect(registry.quitConfirmationSummary() == .init(activeRuns: 2, unsentDrafts: 1))
        } catch {
            await registry.shutdownAllWorkers()
            throw error
        }
        await registry.shutdownAllWorkers()
        #expect(pids.count == 2)
        for pid in pids { #expect(kill(pid, 0) == -1 && errno == ESRCH) }
        #expect(registry.quitConfirmationSummary() == .init(activeRuns: 0, unsentDrafts: 1))
        a.submitDraft()
        #expect(a.state.workerPhase == .closed)
    }

    @Test(.timeLimit(.minutes(1))) func installedPiSwitchWaitsForExtensionConfirmationAndRebindsWorkspace() async throws {
        let executable = try await PiExecutableResolver().resolve()
        let root = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let nextDirectory = root.appending(path: "next", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nextDirectory, withIntermediateDirectories: false)
        let original = try saveConversation("original", in: root)
        let next = try saveConversation("next", in: nextDirectory)
        let fixture = root.appending(path: "confirm.ts")
        try """
            export default function (pi) {
                pi.on("session_before_switch", async (_event, ctx) => ({
                    cancel: !(await ctx.ui.confirm("Switch session?", "Confirm the switch")),
                }));
            }
            """.write(to: fixture, atomically: true, encoding: .utf8)
        let registry = SessionRegistry { directory, mode in
            try PiRPCWorker(options: .init(
                executableURL: executable.executableURL, workingDirectoryURL: directory, sessionMode: mode,
                trustOverride: .noApprove, offline: true,
                extraFlags: offlineFlags(root) + ["--no-extensions", "--extension", fixture.path]
            ))
        }
        let session = registry.openSavedSession(sessionFile: original, workingDirectory: root)
        do {
            try await ready(session)
            for allow in [false, true] {
                let attempt = Task { try await session.switchSessionInWorker(sessionPath: next.path) }
                do {
                    try await eventually { !session.state.blockingDialogs.isEmpty }
                    let dialog = try #require(session.state.blockingDialogs.first)
                    registry.setDisplayedSessions([])
                    await registry.handleMemoryPressure()
                    #expect(session.state.sessionFile == original && !session.canSubmit)
                    session.answerDialog(dialog.id, response: .confirmed(id: dialog.requestId, confirmed: allow))
                } catch {
                    await registry.shutdownAllWorkers()
                    _ = await attempt.result
                    throw error
                }
                if allow {
                    try await attempt.value
                } else {
                    await #expect(throws: SessionRPCActionError.cancelled) { try await attempt.value }
                    #expect(session.state.sessionFile == original)
                }
            }
            try await ready(session)
            #expect(session.state.sessionFile == next)
            #expect(session.state.workingDirectory == nextDirectory)
            #expect(session.state.timelineRows.map(\.id) == [.entry("next")])
        } catch {
            await registry.shutdownAllWorkers()
            throw error
        }
        await registry.shutdownAllWorkers()
    }

    @Test func modelThinkingQueueCompactionAndRetryActions() async throws {
        try await withWorkers { registry, workers, directory in
            let session = registry.openSavedSession(sessionFile: workers[0].file, workingDirectory: directory)
            try await ready(session)
            #expect(try await session.loadAvailableModels().first?["id"]?.stringValue == "fixture")
            #expect(try await session.setModel(provider: "fixture-provider", modelId: "fixture")["provider"]?.stringValue == "fixture-provider")
            #expect(try await session.cycleModel()?.thinkingLevel == .low)
            #expect(try await session.loadAvailableThinkingLevels() == [.off, .low, .high])
            try await session.setThinkingLevel(.high)
            #expect(session.state.thinkingLevel == .high)
            #expect(try await session.cycleThinkingLevel() == .off)
            #expect(session.state.thinkingLevel == .off)
            try await session.setSteeringMode(.all)
            try await session.setFollowUpMode(.all)
            #expect(session.state.steeringMode == .all && session.state.followUpMode == .all)
            session.draftText = "Unsent"
            #expect(try await session.retrieveQueuedText().followUp == ["queued"])
            #expect(session.state.queue.recoveredQueueText == ["queued"])
            #expect(session.draftText == "Unsent")
            #expect(try await session.compact(instructions: "preserve decisions").tokensBefore == 120)
            try await session.setAutoCompaction(false)
            #expect(!session.state.autoCompactionEnabled)
            try await session.setAutoRetry(false)
            try await session.abortRetry()
            #expect(await workers[0].commands.suffix(3) == [.setAutoCompaction(enabled: false), .setAutoRetry(enabled: false), .abortRetry])
        }
    }

    @Test func sessionActionsRespectVetoAndHydrateOnlyVerifiedBindings() async throws {
        try await withWorkers { registry, workers, directory in
            let session = registry.openSavedSession(sessionFile: workers[0].file, workingDirectory: directory)
            try await ready(session)
            try await session.renameSession("Renamed")
            #expect(session.state.sessionName == "Renamed")
            #expect(try await session.loadForkMessages().first?.entryId == "seed")
            let original = session.state
            let next = directory.appending(path: "next.jsonl")
            await workers[0].setVeto(true)
            await #expect(throws: SessionRPCActionError.cancelled) { try await session.switchSessionInWorker(sessionPath: next.path) }
            await #expect(throws: SessionRPCActionError.cancelled) { try await session.fork(entryId: "seed") }
            await #expect(throws: SessionRPCActionError.cancelled) { try await session.cloneCurrentBranch() }
            await #expect(throws: SessionRPCActionError.cancelled) { try await session.replaceWithNewSession(parentSession: nil) }
            #expect(session.state.sessionFile == original.sessionFile && session.state.generation == original.generation)
            #expect(session.state.timelineRows == original.timelineRows && session.draftText.isEmpty)
            await workers[0].setVeto(false)
            try await session.switchSessionInWorker(sessionPath: next.path)
            #expect(session.state.sessionFile == next && session.state.generation != original.generation)
            try await ready(session)
            session.draftText = "Already typing"
            try await session.fork(entryId: "seed")
            #expect(session.state.sessionFile?.lastPathComponent == "fork.jsonl")
            #expect(session.state.pendingPrefill == "Fork text" && session.draftText == "Already typing")
            try await ready(session)
            try await session.cloneCurrentBranch()
            #expect(session.state.sessionFile?.lastPathComponent == "clone.jsonl")
            try await ready(session)
            try await session.replaceWithNewSession(parentSession: next.path)
            #expect(session.state.sessionFile?.lastPathComponent == "new.jsonl")
            try await ready(session)
            let verifiedFile = session.state.sessionFile
            await workers[0].redirectSwitch(to: original.sessionFile)
            await #expect(throws: SessionRPCActionError.unexpectedSession) {
                try await session.switchSessionInWorker(sessionPath: next.path)
            }
            #expect(session.state.sessionFile == verifiedFile && session.state.workerPhase == .closed)
        }
    }

    @Test func inspectionAndExportDecodeIndependentWireResults() async throws {
        try await withWorkers { registry, workers, directory in
            let session = registry.openSavedSession(sessionFile: workers[0].file, workingDirectory: directory)
            try await ready(session)
            #expect(try await session.loadCurrentMessages().first?["content"]?.stringValue == "Agent context")
            let tree = try await session.loadSessionTree()
            #expect(tree.leafId == "seed" && tree.tree.first?.entry["id"]?.stringValue == "seed")
            #expect(try await session.refreshSessionStats().tokens.total == 12)
            #expect(try await session.loadSlashCommands().first?.name == "fixture")
            let path = directory.appending(path: "export.html").path
            #expect(try await session.exportHTML(outputPath: path).path == path)
        }
    }

    @Test func windowStateSelectDraftSyncsDisplayedHandlesAndParksBackground() async throws {
        try await withWorkers(grace: .milliseconds(100)) { registry, workers, directory in
            let window = WindowState(preferencesStore: nil, windowWidth: 1280, sessionRegistry: registry)
            let a = window.openSavedSession(sessionFile: workers[0].file, workingDirectory: directory)
            try await ready(a)
            #expect(registry.displayedHandles == [a.state.handle])

            a.keepLive = true
            let b = window.openSavedSession(sessionFile: workers[1].file, workingDirectory: directory)
            try await ready(b)
            a.keepLive = false
            #expect(registry.displayedHandles == [b.state.handle])

            window.selectDraft(a.state.handle)
            #expect(registry.displayedHandles == [a.state.handle])

            try await eventually { b.state.workerPhase == .dormant }
            try await Task.sleep(for: .milliseconds(150))
            #expect(a.state.workerPhase == .ready)
            #expect(b.state.workerPhase == .dormant)
        }
    }

    @Test func parkedSavedSessionResumesSeamlesslyOnSend() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "saved.jsonl")
        var generation: UInt64 = 0
        let registry = SessionRegistry(parkingPolicy: WorkerParkingPolicy(idleGracePeriod: .milliseconds(50))) { _, _ in
            generation += 1
            return ScriptedSessionWorker(generation: generation, file: file)
        }
        defer { Task { await registry.shutdownAllWorkers() } }

        let window = WindowState(preferencesStore: nil, windowWidth: 1280, sessionRegistry: registry)
        let session = window.openSavedSession(sessionFile: file, workingDirectory: directory)
        try await ready(session)
        #expect(!session.needsExplicitResume)

        window.newConversation()
        try await eventually { session.state.workerPhase == .dormant }

        window.selectDraft(session.state.handle)
        #expect(session.state.workerPhase == .dormant)
        #expect(session.needsExplicitResume)
        #expect(generation == 1)

        session.draftText = "Send after parking"
        session.submitDraft()
        try await eventually { session.state.workerPhase == .ready && session.draftText.isEmpty }
        #expect(!session.needsExplicitResume)
        #expect(generation == 2)

        await registry.shutdownAllWorkers()
    }

    private func offlineFlags(_ root: URL) -> [String] {
        ["--agent-dir", root.appending(path: "agent").path, "--no-tools", "--no-context-files",
         "--no-skills", "--no-prompt-templates", "--no-themes"]
    }

    private func saveConversation(_ id: String, in directory: URL) throws -> URL {
        let file = directory.appending(path: "\(id).jsonl")
        let timestamp = "2026-01-01T00:00:00.000Z"
        let header: [String: Any] = ["type": "session", "version": 3, "id": id, "timestamp": timestamp, "cwd": directory.path]
        let entry: [String: Any] = [
            "type": "message", "id": id, "timestamp": timestamp, "parentId": NSNull(),
            "message": ["role": "user", "content": id, "timestamp": 1_767_225_600_000]
        ]
        var data = Data()
        for record in [header, entry] {
            data.append(try JSONSerialization.data(withJSONObject: record))
            data.append(10)
        }
        try data.write(to: file)
        return file
    }

    private func withWorkers(
        grace: Duration = .seconds(300),
        _ body: (SessionRegistry, [ScriptedSessionWorker], URL) async throws -> Void
    ) async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = ScriptedSessionWorker(generation: 1, file: directory.appending(path: "a.jsonl"))
        let b = ScriptedSessionWorker(generation: 2, file: directory.appending(path: "b.jsonl"))
        let registry = SessionRegistry(parkingPolicy: WorkerParkingPolicy(idleGracePeriod: grace)) { _, mode in
            if mode == .resume(sessionFile: a.file) { return a }
            await b.started(ephemeral: mode == .newPersistent, previousWasStopped: a.didStop)
            return b
        }
        do {
            try await body(registry, [a, b], directory)
        } catch {
            await registry.shutdownAllWorkers()
            throw error
        }
        await registry.shutdownAllWorkers()
    }

    private func ready(_ session: SessionCoordinator) async throws {
        try await eventually { session.state.workerPhase == .ready && !session.state.isReconcilingHistory && !session.state.timelineRows.isEmpty }
    }

    private func eventually(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await predicate()) {
            try #require(ContinuousClock.now < deadline, "Timed out waiting for the session")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func delta(_ text: String) throws -> PiRPCEvent {
        let inbound = try PiRPCInboundRecord.decode(line: """
            {"type":"message_update","message":{"role":"assistant"},"assistantMessageEvent":{"type":"text_delta","contentIndex":0,"delta":"\(text)"}}
            """)
        guard case let .event(event) = inbound else { throw CancellationError() }
        return event
    }
}

actor ScriptedSessionWorker: PiRPCWorkerClient {
    nonisolated let generation: WorkerGeneration
    nonisolated let events: AsyncStream<PiRPCWorkerEvent>
    nonisolated let file: URL
    private let stream: AsyncStream<PiRPCWorkerEvent>.Continuation
    private var currentFile: URL?
    private var veto = false
    private var switchOverride: URL?
    private var shouldHoldMessages = false
    private var pendingMessages: CheckedContinuation<PiRPCResponse, Error>?
    private var shouldHoldGetEntries = false
    private var pendingGetEntries: CheckedContinuation<PiRPCResponse, Error>?
    private var getEntriesWaiting: CheckedContinuation<Void, Never>?
    private(set) var didStop = false
    private(set) var wasStarted = false
    private(set) var previousWasStoppedAtLaunch = false
    private(set) var commands: [PiRPCCommand] = []
    private(set) var answers: [ExtensionUIResponse] = []

    init(generation: UInt64, file: URL) {
        self.generation = WorkerGeneration(rawValue: generation)
        self.file = file
        currentFile = file
        (events, stream) = AsyncStream.makeStream()
    }

    func started(ephemeral: Bool, previousWasStopped: Bool) {
        wasStarted = true
        previousWasStoppedAtLaunch = previousWasStopped
        if ephemeral { currentFile = nil }
    }

    func setVeto(_ veto: Bool) { self.veto = veto }
    func redirectSwitch(to file: URL?) { switchOverride = file }
    func holdMessages() { shouldHoldMessages = true }
    func holdGetEntries() { shouldHoldGetEntries = true }

    func waitForGetEntries() async {
        if pendingGetEntries != nil { return }
        await withCheckedContinuation { getEntriesWaiting = $0 }
    }

    func releaseGetEntries() {
        shouldHoldGetEntries = false
        pendingGetEntries?.resume(returning: currentEntries)
        pendingGetEntries = nil
    }

    func releaseMessages() {
        shouldHoldMessages = false
        pendingMessages?.resume(returning: currentMessages)
        pendingMessages = nil
    }

    func emit(_ event: PiRPCEvent) { publish(.inbound(.event(event))) }
    func publish(_ event: PiRPCWorkerEvent) { stream.yield(event) }
    func sendExtensionUIResponse(_ response: ExtensionUIResponse) { answers.append(response) }

    func shutdown() {
        didStop = true
        pendingMessages?.resume(throwing: PiRPCWorkerError.workerStopped)
        pendingMessages = nil
        pendingGetEntries?.resume(throwing: PiRPCWorkerError.workerStopped)
        pendingGetEntries = nil
        getEntriesWaiting?.resume()
        getEntriesWaiting = nil
        publish(.terminated(exitCode: 0, unexpected: false))
        stream.finish()
    }

    func send(_ command: PiRPCCommand, timeout: Duration?) async throws -> PiRPCResponse {
        commands.append(command)
        let seed: JSONValue = .object(["id": .string("seed"), "type": .string("message"), "message": .object([
            "role": .string("user"), "content": .string("Saved turn")
        ])])
        let model: JSONValue = .object([
            "id": .string("fixture"), "provider": .string("fixture-provider"), "input": .array([.string("text")])
        ])
        switch command {
        case .getState:
            return reply([
                "sessionId": .string(currentFile?.lastPathComponent ?? "ephemeral"), "sessionName": .string("Saved"),
                "model": model,
                "sessionFile": currentFile.map { .string($0.path) } ?? .null,
                "thinkingLevel": .string("off"), "isStreaming": .bool(false), "isCompacting": .bool(false),
                "autoCompactionEnabled": .bool(true), "steeringMode": .string("one-at-a-time"),
                "followUpMode": .string("one-at-a-time"), "messageCount": .number(1), "pendingMessageCount": .number(0)
            ])
        case .getEntries where shouldHoldGetEntries:
            return try await withCheckedThrowingContinuation { continuation in
                pendingGetEntries = continuation
                getEntriesWaiting?.resume()
                getEntriesWaiting = nil
            }
        case .getEntries:
            return currentEntries
        case .prompt(message: "Start delayed run", images: nil, streamingBehavior: nil):
            return reply(["disposition": .string("started")])
        case .prompt:
            return reply(["disposition": .string("handled")])
        case .getAvailableModels:
            return reply(["models": .array([model])])
        case .setModel(provider: "fixture-provider", modelId: "fixture"):
            return PiRPCResponse(success: true, data: model)
        case .cycleModel:
            return reply(["model": model, "thinkingLevel": .string("low"), "isScoped": .bool(false)])
        case .getAvailableThinkingLevels:
            return reply(["levels": .array([.string("off"), .string("low"), .string("high")])])
        case .cycleThinkingLevel:
            return reply(["level": .string("off")])
        case .clearQueue:
            return reply(["steering": .array([]), "followUp": .array([.string("queued")])])
        case .compact(customInstructions: "preserve decisions"):
            return reply(["summary": .string("Decisions"), "firstKeptEntryId": .string("seed"), "tokensBefore": .number(120)])
        case .getForkMessages:
            return reply(["messages": .array([.object(["entryId": .string("seed"), "text": .string("Fork text")])])])
        case let .switchSession(path):
            return replace(with: switchOverride ?? URL(fileURLWithPath: path))
        case .fork(entryId: "seed"):
            return replace(with: file.deletingLastPathComponent().appending(path: "fork.jsonl"), text: "Fork text")
        case .clone:
            return replace(with: file.deletingLastPathComponent().appending(path: "clone.jsonl"))
        case .newSession:
            return replace(with: file.deletingLastPathComponent().appending(path: "new.jsonl"))
        case .getMessages where shouldHoldMessages:
            return try await withCheckedThrowingContinuation { pendingMessages = $0 }
        case .getMessages:
            return currentMessages
        case .getTree:
            return reply(["tree": .array([.object(["entry": seed, "children": .array([])])]), "leafId": .string("seed")])
        case .getSessionStats:
            return reply([
                "sessionId": .string("fixture"), "userMessages": .number(1), "assistantMessages": .number(0),
                "toolCalls": .number(0), "toolResults": .number(0), "totalMessages": .number(1), "cost": .number(0),
                "contextUsage": .object(["tokens": .number(25), "contextWindow": .number(100), "percent": .number(25)]),
                "tokens": .object(["input": .number(12), "output": .number(0), "cacheRead": .number(0), "cacheWrite": .number(0), "total": .number(12)])
            ])
        case .getCommands:
            return reply(["commands": .array([.object([
                "name": .string("fixture"), "source": .string("extension"), "sourceInfo": .object([
                    "path": .string("fixture.ts"), "source": .string("local"), "scope": .string("project"), "origin": .string("top-level")
                ])
            ])])])
        case let .exportHTML(outputPath: path?):
            return reply(["path": .string(path)])
        case .setThinkingLevel(.high), .setSteeringMode(.all), .setFollowUpMode(.all), .setAutoCompaction(false),
             .setAutoRetry(false), .abortRetry, .setSessionName(name: "Renamed"):
            return PiRPCResponse(success: true)
        default:
            return PiRPCResponse(success: false, error: "Unexpected fixture command: \(command.wireType)")
        }
    }

    private var currentEntries: PiRPCResponse {
        let seed: JSONValue = .object(["id": .string("seed"), "type": .string("message"), "message": .object([
            "role": .string("user"), "content": .string("Saved turn")
        ])])
        return reply(["leafId": .string("seed"), "entries": .array([seed])])
    }

    private var currentMessages: PiRPCResponse {
        reply(["messages": .array([.object(["role": .string("user"), "content": .string("Agent context")])])])
    }

    private func replace(with file: URL, text: String? = nil) -> PiRPCResponse {
        if veto { return reply(["cancelled": .bool(true)]) }
        currentFile = file
        var result: [String: JSONValue] = ["cancelled": .bool(false)]
        if let text { result["text"] = .string(text) }
        return reply(result)
    }

    private func reply(_ fields: [String: JSONValue]) -> PiRPCResponse {
        PiRPCResponse(success: true, data: .object(fields))
    }
}
