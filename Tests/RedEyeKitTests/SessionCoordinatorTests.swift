import Darwin
import Foundation
@testable import RedEyeKit
import Testing

@MainActor
struct SessionCoordinatorTests {
    @Test func routesLiveInteractionAndReopensWithoutReplaying() async throws {
        let first = ConversationWorker(generation: 1)
        let second = ConversationWorker(generation: 2)
        var launches = 0
        let session = SessionCoordinator { _, _ in
            launches += 1
            return launches == 1 ? first : second
        }
        do {
            let workspace = FileManager.default.temporaryDirectory
            session.chooseWorkspace(workspace)
            session.draftText = "Initial turn"
            #expect(launches == 0)
            session.submitDraft()
            try await eventually { await first.promptCount == 1 }
            #expect(launches == 1)
            await first.emit(.agentStart)
            await first.emit(.messageStart(message: .object(["role": .string("assistant")])))
            for token in ["Streaming", " ", "reply"] { await first.emit(try update(token)) }
            for id in ["a", "b"] {
                await first.emit(.toolExecutionStart(toolCallId: id, toolName: "read", args: .object([:]), parentToolCallId: nil))
            }
            try await eventually {
                guard case let .assistant(blocks, streaming, _, _) = session.state.timelineRows.last?.content,
                      case let .text(_, text) = blocks.first else { return false }
                return Set(session.state.tools.keys) == ["a", "b"] && streaming && text == "Streaming reply"
            }

            let requests: [(ExtensionUIRequest, ExtensionUIResponse)] = [
                (.confirm(id: "confirm", title: "Confirm", message: "Continue?", timeout: nil), .confirmed(id: "confirm", confirmed: true)),
                (.select(id: "select", title: "Select", options: ["choice"], timeout: nil), .value(id: "select", value: "choice")),
                (.input(id: "input", title: "Input", placeholder: nil, timeout: nil), .value(id: "input", value: "text")),
                (.editor(id: "editor", title: "Editor", prefill: nil), .value(id: "editor", value: "first\nsecond"))
            ]
            for (request, _) in requests { await first.request(request) }
            try await eventually { session.state.blockingDialogs.count == requests.count }
            for (request, response) in requests {
                let dialog = try #require(session.state.blockingDialogs.first)
                #expect(dialog.requestId == request.id)
                session.answerDialog(dialog.id, response: response)
                session.cancelDialog(dialog.id)
                try await eventually { await first.answers.contains(response) }
            }
            #expect(await first.answers == requests.map(\.1))
            #expect(await first.promptCount == 1)
            await first.acceptPrompt()
            try await eventually { session.state.submission == .accepted(.started) }
            session.draftText = "Keep this draft"
            session.stopRun()
            try await eventually { session.state.stopRunState == .idle && session.canSubmit }
            #expect(await first.commands.filter { $0 == .clearQueue || $0 == .abort } == [.clearQueue, .abort])
            #expect(session.state.queue.recoveredQueueText == ["undelivered"])
            #expect(session.draftText == "Keep this draft")

            session.submitDraft()
            try await eventually { await first.promptCount == 2 }
            await first.crash()
            try await eventually {
                if case .unknownOutcome = session.state.submission { return true }
                return false
            }
            session.resumeSavedSession(sessionFile: ConversationWorker.file, workingDirectory: workspace)
            try await eventually { session.state.timelineRows.map(\.id) == [.entry("saved")] }
            #expect(session.draftText == "Keep this draft")
            #expect(await second.promptCount == 0)
            #expect(launches == 2)
        } catch {
            await session.shutdown()
            throw error
        }
        await session.shutdown()
    }

    @Test(.timeLimit(.minutes(1))) func realPiPersistsShellAndReopensHistory() async throws {
        let executable: ResolvedPiExecutable
        do {
            executable = try await PiExecutableResolver().resolve()
        } catch PiExecutableResolverError.missingExecutable(nil) {
            return
        }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var children: [Int32] = []
        let factory: SessionCoordinator.WorkerFactory = { directory, mode in
            let worker = try PiRPCWorker(options: PiWorkerLaunchOptions(
                executableURL: executable.executableURL, workingDirectoryURL: directory, sessionMode: mode,
                trustOverride: .noApprove, offline: true,
                extraFlags: ["--agent-dir", root.appending(path: "agent").path, "--no-context-files", "--no-extensions",
                             "--no-tools", "--no-skills", "--no-prompt-templates", "--no-themes"]
            ))
            children.append(worker.processIdentifier)
            return worker
        }
        let seedFile = try savedConversation(in: root, workspace: workspace)
        let initial = SessionCoordinator(workerFactory: factory)
        let reopened = SessionCoordinator(workerFactory: factory)
        do {
            initial.resumeSavedSession(sessionFile: seedFile, workingDirectory: workspace)
            try await eventually { initial.state.workerPhase == .ready && initial.state.authoritativeRows.count == 1 }
            #expect(initial.state.sessionId == "session-fixture")
            #expect(initial.state.sessionFile == seedFile)
            initial.draftText = "!echo hello-red-eye"
            initial.submitDraft()
            try await eventually { initial.state.authoritativeRows.contains(where: Self.isHello) }
            let file = try #require(initial.state.sessionFile)
            let generation = initial.state.generation
            await initial.shutdown()
            #expect(FileManager.default.fileExists(atPath: file.path))
            reopened.resumeSavedSession(sessionFile: file, workingDirectory: workspace)
            try await eventually { reopened.state.authoritativeRows.contains(where: Self.isHello) }
            #expect(reopened.state.generation != generation)
            let rows = reopened.state.timelineRows
            #expect(rows.filter { $0.role == .user }.count == 1)
            #expect(rows.filter(Self.isHello).count == 1)
            #expect(Set(rows.map(\.id)).count == rows.count)
        } catch {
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

    @Test func failedResumeRetainsSessionFileAndWorkspaceAndRetriesResume() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let seedFile = try savedConversation(in: root, workspace: workspace)
        let canonicalFile = SessionRegistry.canonicalSessionFileURL(seedFile)
        let canonicalWorkspace = workspace.standardizedFileURL.resolvingSymlinksInPath()

        @MainActor final class ResumeFactoryState {
            var shouldFail = true
            var launchedModes: [PiWorkerLaunchOptions.SessionMode] = []
        }
        let factoryState = ResumeFactoryState()
        let worker = ConversationWorker(generation: 1, sessionFile: canonicalFile)
        let session = SessionCoordinator { _, mode in
            factoryState.launchedModes.append(mode)
            if factoryState.shouldFail {
                throw PiExecutableResolverError.missingExecutable(nil)
            }
            return worker
        }

        session.resumeSavedSession(sessionFile: seedFile, workingDirectory: workspace)
        #expect(session.state.sessionFile == canonicalFile)
        #expect(session.state.workingDirectory == canonicalWorkspace)

        try await eventually {
            if case .failed = session.state.workerPhase { return true }
            return false
        }
        #expect(session.state.sessionFile == canonicalFile)
        #expect(session.state.workingDirectory == canonicalWorkspace)

        session.draftText = "Do not create new session"
        session.submitDraft()
        #expect(factoryState.launchedModes == [.resume(sessionFile: canonicalFile)])
        #expect(session.state.lastError == "Resume the saved conversation before sending. Your draft has not been sent.")

        factoryState.shouldFail = false
        session.resumeSavedSession(sessionFile: seedFile, workingDirectory: workspace)
        try await eventually { session.state.workerPhase == .ready }
        #expect(factoryState.launchedModes == [.resume(sessionFile: canonicalFile), .resume(sessionFile: canonicalFile)])
        #expect(session.state.sessionFile == canonicalFile)
        #expect(session.state.workingDirectory == canonicalWorkspace)
        #expect(session.draftText == "Do not create new session")
        await session.shutdown()
    }

    @Test func recoversFullHistoryFromLocalSessionFileOnRecordTooLarge() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionFile = root.appending(path: "large-local.jsonl")
        let timestamp = "2026-01-01T00:00:00.000Z"
        let records: [[String: Any]] = [
            ["type": "session", "version": 3, "id": "sess-oversize-ok", "timestamp": timestamp, "cwd": workspace.path],
            ["type": "message", "id": "e1", "parentId": NSNull(), "message": ["role": "user", "content": "Prompt with image"]],
            ["type": "message", "id": "e2", "parentId": "e1", "message": ["role": "assistant", "content": [["type": "text", "text": "Recovered reply"]]]]
        ]
        var body = Data()
        for record in records {
            body.append(try JSONSerialization.data(withJSONObject: record))
            body.append(10)
        }
        try body.write(to: sessionFile)

        let canonicalFile = SessionRegistry.canonicalSessionFileURL(sessionFile)
        let worker = ConversationWorker(generation: 1, sessionFile: canonicalFile, holdGetEntries: true)
        let session = SessionCoordinator { _, _ in worker }

        session.resumeSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        try await eventually {
            await worker.getEntriesCount == 1 && session.state.pendingReconciliationCommandId != nil
        }

        await worker.emitFramingError(.recordTooLarge(byteCount: 20_000_000, limit: JSONLFramer.defaultMaxRecordBytes))
        try await eventually {
            session.state.authoritativeRows.map(\.id) == [.entry("e1"), .entry("e2")]
                && !session.state.isReconcilingHistory
        }

        #expect(session.state.historyTruncated == false)
        #expect(session.state.historyOversizeBlocked == true)
        #expect(session.state.activeLeafId == "e2")

        await worker.emit(.agentSettled(aborted: false))
        try await Task.sleep(for: .milliseconds(50))
        #expect(await worker.getEntriesCount == 1)
        #expect(session.state.authoritativeRows.map(\.id) == [.entry("e1"), .entry("e2")])

        await session.shutdown()
    }

    @Test func rejectsStaleLocalHistoryFallbackWhenWorkerGenerationChanges() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let firstFile = root.appending(path: "first.jsonl")
        let timestamp = "2026-01-01T00:00:00.000Z"
        var firstData = try JSONSerialization.data(withJSONObject: [
            "type": "session", "version": 3, "id": "sess-first", "timestamp": timestamp, "cwd": workspace.path
        ])
        firstData.append(10)
        var parentId: String?
        for index in 0..<500 {
            let entryId = "first-\(index)"
            let line = try JSONSerialization.data(withJSONObject: [
                "type": "message",
                "id": entryId,
                "parentId": parentId as Any,
                "message": ["role": "user", "content": String(repeating: "payload ", count: 40)]
            ])
            firstData.append(line)
            firstData.append(10)
            parentId = entryId
        }
        try firstData.write(to: firstFile)

        let secondFile = root.appending(path: "second.jsonl")
        var secondData = Data()
        for record in [
            ["type": "session", "version": 3, "id": "sess-second", "timestamp": timestamp, "cwd": workspace.path],
            ["type": "message", "id": "second-1", "parentId": NSNull(), "message": ["role": "user", "content": "Second session"]]
        ] as [[String: Any]] {
            secondData.append(try JSONSerialization.data(withJSONObject: record))
            secondData.append(10)
        }
        try secondData.write(to: secondFile)

        let canonicalFirst = SessionRegistry.canonicalSessionFileURL(firstFile)
        let canonicalSecond = SessionRegistry.canonicalSessionFileURL(secondFile)
        let firstWorker = ConversationWorker(generation: 1, sessionFile: canonicalFirst, holdGetEntries: true)
        let secondWorker = ConversationWorker(
            generation: 2,
            sessionFile: canonicalSecond,
            entries: [.object([
                "id": .string("second-1"),
                "type": .string("message"),
                "message": .object(["role": .string("user"), "content": .string("Second session")])
            ])],
            leafId: "second-1"
        )
        @MainActor final class LaunchCounter {
            var count = 0
        }
        let launches = LaunchCounter()
        let session = SessionCoordinator { _, _ in
            launches.count += 1
            return launches.count == 1 ? firstWorker : secondWorker
        }

        session.resumeSavedSession(sessionFile: firstFile, workingDirectory: workspace)
        try await eventually {
            await firstWorker.getEntriesCount == 1 && session.state.pendingReconciliationCommandId != nil
        }

        await firstWorker.emitFramingError(.recordTooLarge(byteCount: 20_000_000, limit: JSONLFramer.defaultMaxRecordBytes))
        await session.shutdown()

        session.resumeSavedSession(sessionFile: secondFile, workingDirectory: workspace)
        try await eventually {
            session.state.workerPhase == .ready && session.state.authoritativeRows.map(\.id) == [.entry("second-1")]
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.state.sessionFile == canonicalSecond)
        #expect(session.state.authoritativeRows.map(\.id) == [.entry("second-1")])
        #expect(session.state.historyTruncated == false)

        await session.shutdown()
    }

    @Test func incrementalRecordTooLargeProjectsLatestPersistedLeafBeyondCachedLeaf() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionFile = root.appending(path: "incremental-oversize.jsonl")
        let timestamp = "2026-01-01T00:00:00.000Z"
        let initialRecords: [[String: Any]] = [
            ["type": "session", "version": 3, "id": "sess-inc", "timestamp": timestamp, "cwd": workspace.path],
            ["type": "message", "id": "e1", "parentId": NSNull(), "message": ["role": "user", "content": "First turn"]]
        ]
        var body = Data()
        for record in initialRecords {
            body.append(try JSONSerialization.data(withJSONObject: record))
            body.append(10)
        }
        try body.write(to: sessionFile)

        let canonicalFile = SessionRegistry.canonicalSessionFileURL(sessionFile)
        let worker = ConversationWorker(
            generation: 1,
            sessionFile: canonicalFile,
            entries: [.object([
                "id": .string("e1"),
                "type": .string("message"),
                "message": .object(["role": .string("user"), "content": .string("First turn")])
            ])],
            leafId: "e1"
        )
        let session = SessionCoordinator { _, _ in worker }

        session.resumeSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        try await eventually {
            session.state.workerPhase == .ready
                && session.state.activeLeafId == "e1"
                && !session.state.isReconcilingHistory
        }

        await worker.setHoldGetEntries(true)
        let appendedLine = try JSONSerialization.data(withJSONObject: [
            "type": "message",
            "id": "e2",
            "parentId": "e1",
            "message": ["role": "assistant", "content": [["type": "text", "text": "Second turn"]]]
        ])
        body.append(appendedLine)
        body.append(10)
        try body.write(to: sessionFile)

        await worker.emit(.agentStart)
        await worker.emit(.messageEnd(message: .object([
            "role": .string("assistant"),
            "content": .array([.object(["type": .string("text"), "text": .string("Second turn")])])
        ])))
        await worker.emit(.agentSettled(aborted: false))
        try await eventually {
            await worker.getEntriesCount == 2 && session.state.pendingReconciliationCommandId != nil
        }

        await worker.emitFramingError(.recordTooLarge(byteCount: 20_000_000, limit: JSONLFramer.defaultMaxRecordBytes))
        try await eventually {
            session.state.activeLeafId == "e2" && !session.state.isReconcilingHistory
        }

        #expect(session.state.authoritativeRows.map(\.id) == [.entry("e1"), .entry("e2")])
        #expect(session.state.streamingOverlay.rows.isEmpty)
        #expect(session.state.historyTruncated == false)
        #expect(session.state.historyOversizeBlocked == true)

        await session.shutdown()
    }

    @Test func activityDuringInFlightLocalFallbackDiscardsStaleSnapshotAndReReadsWithoutDuplicates() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionFile = root.appending(path: "race-local.jsonl")
        let timestamp = "2026-01-01T00:00:00.000Z"
        var body = try JSONSerialization.data(withJSONObject: [
            "type": "session", "version": 3, "id": "sess-race", "timestamp": timestamp, "cwd": workspace.path
        ])
        body.append(10)
        let seedLine = try JSONSerialization.data(withJSONObject: [
            "type": "message",
            "id": "seed-0",
            "parentId": NSNull(),
            "message": ["role": "user", "content": "Initial message"]
        ])
        body.append(seedLine)
        body.append(10)
        try body.write(to: sessionFile)

        actor ReadGate {
            private var callCount = 0
            private var firstStarted: CheckedContinuation<Void, Never>?
            private var firstRelease: CheckedContinuation<Void, Never>?

            func waitIfFirst() async {
                callCount += 1
                guard callCount == 1 else { return }
                firstStarted?.resume()
                firstStarted = nil
                await withCheckedContinuation { firstRelease = $0 }
            }

            func waitForFirstStart() async {
                if callCount >= 1 { return }
                await withCheckedContinuation { firstStarted = $0 }
            }

            func releaseFirst() {
                firstRelease?.resume()
                firstRelease = nil
            }
        }

        let gate = ReadGate()
        let canonicalFile = SessionRegistry.canonicalSessionFileURL(sessionFile)
        let worker = ConversationWorker(generation: 1, sessionFile: canonicalFile, holdGetEntries: true)
        let session = SessionCoordinator { _, _ in worker }
        session.localHistoryReader = { url in
            await gate.waitIfFirst()
            return try await LocalSessionHistoryReader.read(from: url)
        }

        session.resumeSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        try await eventually {
            await worker.getEntriesCount == 1 && session.state.pendingReconciliationCommandId != nil
        }

        await worker.emitFramingError(.recordTooLarge(byteCount: 20_000_000, limit: JSONLFramer.defaultMaxRecordBytes))
        await gate.waitForFirstStart()
        #expect(session.state.isReconcilingHistory == true)

        await worker.emit(.agentStart)
        await worker.emit(.messageEnd(message: .object([
            "role": .string("assistant"),
            "content": .array([.object(["type": .string("text"), "text": .string("Live turn during fallback")])])
        ])))
        try await eventually {
            session.state.streamingOverlay.rows.count == 1 && session.state.runPhase == .working
        }

        await gate.releaseFirst()
        try await eventually {
            !session.state.isReconcilingHistory && session.state.needsDeferredReconciliation
        }
        #expect(session.state.authoritativeRows.isEmpty)
        #expect(session.state.streamingOverlay.rows.count == 1)

        let liveEntry = try JSONSerialization.data(withJSONObject: [
            "type": "message",
            "id": "live-turn",
            "parentId": "seed-0",
            "message": ["role": "assistant", "content": [["type": "text", "text": "Live turn during fallback"]]]
        ])
        body.append(liveEntry)
        body.append(10)
        try body.write(to: sessionFile)

        await worker.emit(.agentSettled(aborted: false))
        try await eventually {
            session.state.activeLeafId == "live-turn"
                && !session.state.isReconcilingHistory
                && session.state.streamingOverlay.rows.isEmpty
        }

        let rows = session.state.timelineRows
        #expect(rows.map(\.id) == [.entry("seed-0"), .entry("live-turn")])
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(await worker.getEntriesCount == 1)

        await session.shutdown()
    }

    @Test func truncatedLocalFallbackPreservesStreamingOverlayAndSkipsRepeatedReads() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionFile = root.appending(path: "truncated-local.jsonl")
        let timestamp = "2026-01-01T00:00:00.000Z"
        var body = try JSONSerialization.data(withJSONObject: [
            "type": "session", "version": 3, "id": "sess-truncated", "timestamp": timestamp, "cwd": workspace.path
        ])
        body.append(10)
        for (id, parent, text) in [
            ("seed-0", NSNull() as Any, "First prefix message"),
            ("seed-1", "seed-0" as Any, "Second message past cap")
        ] {
            let line = try JSONSerialization.data(withJSONObject: [
                "type": "message",
                "id": id,
                "parentId": parent,
                "message": ["role": "user", "content": text]
            ])
            body.append(line)
            body.append(10)
        }
        try body.write(to: sessionFile)

        actor ReadCounter {
            private(set) var count = 0
            func increment() { count += 1 }
        }

        let counter = ReadCounter()
        let canonicalFile = SessionRegistry.canonicalSessionFileURL(sessionFile)
        let worker = ConversationWorker(generation: 1, sessionFile: canonicalFile, holdGetEntries: true)
        let session = SessionCoordinator { _, _ in worker }
        session.localHistoryReader = { url in
            await counter.increment()
            return try await LocalSessionHistoryReader.read(from: url, maxEntries: 1)
        }

        session.resumeSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        try await eventually {
            await worker.getEntriesCount == 1 && session.state.pendingReconciliationCommandId != nil
        }

        await worker.emit(.agentStart)
        await worker.emit(.messageEnd(message: .object([
            "role": .string("assistant"),
            "content": .array([.object(["type": .string("text"), "text": .string("Live tail message")])])
        ])))
        try await eventually {
            session.state.streamingOverlay.rows.count == 1 && session.state.runPhase == .working
        }

        await worker.emitFramingError(.recordTooLarge(byteCount: 20_000_000, limit: JSONLFramer.defaultMaxRecordBytes))
        try await eventually {
            session.state.historyTruncated && !session.state.isReconcilingHistory
        }

        #expect(session.state.authoritativeRows.map(\.id) == [.entry("seed-0")])
        #expect(session.state.streamingOverlay.rows.count == 1)
        #expect(session.state.timelineRows.count == 2)
        #expect(session.state.historyOversizeBlocked == true)

        await worker.emit(.agentSettled(aborted: false))
        await worker.emit(.entryAppended(entry: .object(["id": .string("live-1")])))
        try await eventually {
            session.state.runPhase == .idle
        }
        try await Task.sleep(for: .milliseconds(50))

        #expect(await counter.count == 1)
        #expect(session.state.streamingOverlay.rows.count == 1)
        #expect(session.state.timelineRows.count == 2)

        await session.shutdown()
    }

    @Test func recordTooLargeDefersHistoryTruncatedWhileLocalFallbackIsInFlightAndSetsItImmediatelyForEphemeral() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionFile = root.appending(path: "deferred-oversize.jsonl")
        let timestamp = "2026-01-01T00:00:00.000Z"
        let records: [[String: Any]] = [
            ["type": "session", "version": 3, "id": "sess-deferred", "timestamp": timestamp, "cwd": workspace.path],
            ["type": "message", "id": "e1", "parentId": NSNull(), "message": ["role": "user", "content": "Prompt"]],
            ["type": "message", "id": "e2", "parentId": "e1", "message": ["role": "assistant", "content": [["type": "text", "text": "Reply"]]]]
        ]
        var body = Data()
        for record in records {
            body.append(try JSONSerialization.data(withJSONObject: record))
            body.append(10)
        }
        try body.write(to: sessionFile)

        actor ReadGate {
            private var started = false
            private var onStart: CheckedContinuation<Void, Never>?
            private var onRelease: CheckedContinuation<Void, Never>?

            func pause() async {
                started = true
                onStart?.resume()
                onStart = nil
                await withCheckedContinuation { onRelease = $0 }
            }

            func waitUntilStarted() async {
                if started { return }
                await withCheckedContinuation { onStart = $0 }
            }

            func release() {
                onRelease?.resume()
                onRelease = nil
            }
        }

        let gate = ReadGate()
        let canonicalFile = SessionRegistry.canonicalSessionFileURL(sessionFile)
        let savedWorker = ConversationWorker(generation: 1, sessionFile: canonicalFile, holdGetEntries: true)
        let savedSession = SessionCoordinator { _, _ in savedWorker }
        savedSession.localHistoryReader = { url in
            await gate.pause()
            return try await LocalSessionHistoryReader.read(from: url)
        }

        savedSession.resumeSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        try await eventually {
            await savedWorker.getEntriesCount == 1 && savedSession.state.pendingReconciliationCommandId != nil
        }

        await savedWorker.emitFramingError(.recordTooLarge(byteCount: 20_000_000, limit: JSONLFramer.defaultMaxRecordBytes))
        await gate.waitUntilStarted()

        #expect(savedSession.state.isReconcilingHistory == true)
        #expect(savedSession.state.historyTruncated == false)
        #expect(savedSession.state.historyOversizeBlocked == true)
        #expect(savedSession.state.pendingReconciliationCommandId == nil)

        await gate.release()
        try await eventually {
            savedSession.state.authoritativeRows.map(\.id) == [.entry("e1"), .entry("e2")]
                && !savedSession.state.isReconcilingHistory
        }
        #expect(savedSession.state.historyTruncated == false)

        await savedSession.shutdown()

        let ephemeralWorker = ConversationWorker(generation: 2, sessionFile: nil, holdGetEntries: true)
        let ephemeralSession = SessionCoordinator { _, _ in ephemeralWorker }
        ephemeralSession.chooseWorkspace(workspace)
        ephemeralSession.draftText = "Hello"
        ephemeralSession.submitDraft()
        try await eventually { await ephemeralWorker.promptCount == 1 }
        await ephemeralWorker.acceptPrompt()
        await ephemeralWorker.emit(.agentSettled(aborted: false))
        try await eventually {
            await ephemeralWorker.getEntriesCount == 1 && ephemeralSession.state.pendingReconciliationCommandId != nil
        }

        await ephemeralWorker.emitFramingError(.recordTooLarge(byteCount: 20_000_000, limit: JSONLFramer.defaultMaxRecordBytes))
        try await eventually {
            ephemeralSession.state.historyTruncated && !ephemeralSession.state.isReconcilingHistory
        }
        #expect(ephemeralSession.state.historyOversizeBlocked == true)

        await ephemeralSession.shutdown()
    }

    @Test func previewSavedSessionLoadsLocalHistoryWithoutStartingWorker() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionFile = root.appending(path: "preview.jsonl")
        let timestamp = "2026-01-01T00:00:00.000Z"
        let records: [[String: Any]] = [
            ["type": "session", "version": 3, "id": "sess-preview", "timestamp": timestamp, "cwd": workspace.path],
            ["type": "session_info", "id": "info-1", "parentId": NSNull(), "name": "Preview Title"],
            ["type": "message", "id": "e1", "parentId": "info-1", "message": ["role": "user", "content": "Hello local preview"]],
            ["type": "message", "id": "e2", "parentId": "e1", "message": ["role": "assistant", "content": [["type": "text", "text": "Instant reply"]]]]
        ]
        var body = Data()
        for record in records {
            body.append(try JSONSerialization.data(withJSONObject: record))
            body.append(10)
        }
        try body.write(to: sessionFile)

        var launches = 0
        let session = SessionCoordinator { _, _ in
            launches += 1
            return ConversationWorker(generation: UInt64(launches), sessionFile: sessionFile)
        }

        session.previewSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        await session.waitForPreviewLoad()

        #expect(launches == 0)
        #expect(!session.ownsWorker)
        #expect(session.state.workerPhase == .dormant)
        #expect(session.state.sessionId == "sess-preview")
        #expect(session.state.sessionName == "Preview Title")
        #expect(session.state.authoritativeRows.map(\.id) == [.entry("e1"), .entry("e2")])
        #expect(session.state.isReconcilingHistory == false)
    }

    @Test func submittingPromptInPreviewedSessionResumesAndReconcilesWithoutDuplicates() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionFile = root.appending(path: "seamless.jsonl")
        let canonicalFile = SessionRegistry.canonicalSessionFileURL(sessionFile)
        let timestamp = "2026-01-01T00:00:00.000Z"
        let records: [[String: Any]] = [
            ["type": "session", "version": 3, "id": "sess-seamless", "timestamp": timestamp, "cwd": workspace.path],
            ["type": "message", "id": "e1", "parentId": NSNull(), "message": ["role": "user", "content": "Prior question"]],
            ["type": "message", "id": "e2", "parentId": "e1", "message": ["role": "assistant", "content": [["type": "text", "text": "Prior answer"]]]]
        ]
        var body = Data()
        for record in records {
            body.append(try JSONSerialization.data(withJSONObject: record))
            body.append(10)
        }
        try body.write(to: sessionFile)

        var launchedModes: [PiWorkerLaunchOptions.SessionMode] = []
        let worker = ConversationWorker(
            generation: 1,
            sessionFile: canonicalFile,
            entries: [
                .object(["id": .string("e3"), "parentId": .string("e2"), "type": .string("message"), "message": .object(["role": .string("user"), "content": .string("Follow up")])]),
                .object(["id": .string("e4"), "parentId": .string("e3"), "type": .string("message"), "message": .object(["role": .string("assistant"), "content": .array([.object(["type": .string("text"), "text": .string("New reply")])])])])
            ],
            leafId: "e4"
        )
        let session = SessionCoordinator { _, mode in
            launchedModes.append(mode)
            return worker
        }

        session.previewSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        await session.waitForPreviewLoad()
        #expect(launchedModes.isEmpty)
        #expect(session.state.authoritativeRows.map(\.id) == [.entry("e1"), .entry("e2")])

        session.draftText = "Follow up"
        session.submitDraft()
        try await eventually { await worker.promptCount == 1 }
        #expect(launchedModes == [.resume(sessionFile: canonicalFile)])
        await worker.acceptPrompt()
        await worker.emit(.agentStart)
        await worker.emit(.messageStart(message: .object(["role": .string("user"), "content": .string("Follow up")])))
        await worker.emit(.messageStart(message: .object(["role": .string("assistant")])))
        await worker.emit(try update("New reply"))
        await worker.emit(.messageEnd(message: .object(["role": .string("assistant"), "content": .array([.object(["type": .string("text"), "text": .string("New reply")])])])))
        await worker.emit(.agentSettled(aborted: false))

        try await eventually {
            session.state.activeLeafId == "e4"
                && !session.state.isReconcilingHistory
                && session.state.streamingOverlay.rows.isEmpty
        }

        #expect(session.state.timelineRows.map(\.id) == [.entry("e1"), .entry("e2"), .entry("e3"), .entry("e4")])
        #expect(Set(session.state.timelineRows.map(\.id)).count == 4)
        #expect(session.draftText.isEmpty)

        await session.shutdown()
    }

    @Test func cancelPreviewLoadDiscardsLateSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appending(path: "a.jsonl")
        let fileB = root.appending(path: "b.jsonl")
        let timestamp = "2026-01-01T00:00:00.000Z"
        for (file, id, text) in [(fileA, "a1", "Session A"), (fileB, "b1", "Session B")] {
            let lines: [[String: Any]] = [
                ["type": "session", "version": 3, "id": id, "timestamp": timestamp, "cwd": workspace.path],
                ["type": "message", "id": id, "parentId": NSNull(), "message": ["role": "user", "content": text]]
            ]
            var data = Data()
            for line in lines {
                data.append(try JSONSerialization.data(withJSONObject: line))
                data.append(10)
            }
            try data.write(to: file)
        }

        actor Gate {
            private var started = false
            private var onStart: CheckedContinuation<Void, Never>?
            private var onRelease: CheckedContinuation<Void, Never>?

            func waitForA() async {
                started = true
                onStart?.resume()
                onStart = nil
                await withCheckedContinuation { onRelease = $0 }
            }

            func waitUntilStarted() async {
                if started { return }
                await withCheckedContinuation { onStart = $0 }
            }

            func release() {
                onRelease?.resume()
                onRelease = nil
            }
        }

        let gate = Gate()
        let session = SessionCoordinator { _, _ in
            ConversationWorker(generation: 1, sessionFile: fileA)
        }
        session.localHistoryReader = { url in
            if url.lastPathComponent == "a.jsonl" {
                await gate.waitForA()
            }
            return try await LocalSessionHistoryReader.read(from: url)
        }

        session.previewSavedSession(sessionFile: fileA, workingDirectory: workspace)
        await gate.waitUntilStarted()
        #expect(session.state.isReconcilingHistory == true)

        session.previewSavedSession(sessionFile: fileB, workingDirectory: workspace)
        await session.waitForPreviewLoad()
        #expect(session.state.authoritativeRows.map(\.id) == [.entry("b1")])
        #expect(session.state.isReconcilingHistory == false)

        await gate.release()
        try await Task.sleep(for: .milliseconds(30))
        #expect(session.state.authoritativeRows.map(\.id) == [.entry("b1")])
        #expect(session.state.sessionFile == SessionRegistry.canonicalSessionFileURL(fileB))
    }

    @Test func previewSavedSessionReloadsWhenBackingFileChangesExternallyWithoutStartingWorker() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let workspace = root.appending(path: "workspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionFile = root.appending(path: "external-update.jsonl")
        let timestamp = "2026-01-01T00:00:00.000Z"
        func encodeLine(_ object: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: object) + Data("\n".utf8)
        }

        var body = Data()
        body.append(try encodeLine(["type": "session", "version": 3, "id": "sess-ext", "timestamp": timestamp, "cwd": workspace.path]))
        body.append(try encodeLine(["type": "session_info", "id": "info-1", "parentId": NSNull(), "name": "Initial Name"]))
        body.append(try encodeLine(["type": "message", "id": "e1", "parentId": "info-1", "message": ["role": "user", "content": "First turn"]]))
        try body.write(to: sessionFile)

        var launches = 0
        let session = SessionCoordinator { _, _ in
            launches += 1
            return ConversationWorker(generation: UInt64(launches), sessionFile: sessionFile)
        }

        session.previewSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        await session.waitForPreviewLoad()
        #expect(launches == 0)
        #expect(session.state.sessionName == "Initial Name")
        #expect(session.state.authoritativeRows.map(\.id) == [.entry("e1")])

        body.append(try encodeLine(["type": "session_info", "id": "info-2", "parentId": "e1", "name": "Renamed Externally"]))
        body.append(try encodeLine(["type": "message", "id": "e2", "parentId": "info-2", "message": ["role": "assistant", "content": [["type": "text", "text": "External reply"]]]]))
        try body.write(to: sessionFile)

        session.previewSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        await session.waitForPreviewLoad()
        #expect(launches == 0)
        #expect(!session.ownsWorker)
        #expect(session.state.workerPhase == .dormant)
        #expect(session.state.sessionName == "Renamed Externally")
        #expect(session.state.authoritativeRows.map(\.id) == [.entry("e1"), .entry("e2")])
    }

    @Test(arguments: [false, true])
    func appliesLaunchSelectionsBeforeFirstPrompt(modelAlreadySelected: Bool) async throws {
        let workspace = FileManager.default.temporaryDirectory
        let choice = ModelOption(provider: "local", modelID: "writer")
        let worker = ConversationWorker(generation: 1, sessionFile: nil, model: modelAlreadySelected ? choice : nil)
        var launches = 0
        let session = SessionCoordinator(state: .init(workingDirectory: workspace)) { _, _ in
            launches += 1
            return worker
        }

        do {
            try await session.chooseModel(choice)
            try await session.chooseThinkingLevel(.high)
            #expect(session.presentedModelLabel == "local/writer")
            #expect(session.presentedThinkingLevel == .high)
            #expect(launches == 0)
            #expect(await worker.commands.isEmpty)

            session.draftText = "Find the entry point"
            session.submitDraft()
            try await eventually { await worker.promptCount == 1 }
            let prompt = PiRPCCommand.prompt(message: "Find the entry point")
            let settingsAndPrompt = [
                PiRPCCommand.setModel(provider: "local", modelId: "writer"),
                .getAvailableThinkingLevels,
                .setThinkingLevel(.high),
                prompt
            ]
            let expected = [.getState] + (modelAlreadySelected ? Array(settingsAndPrompt.dropFirst()) : settingsAndPrompt)
            #expect(await worker.commands == expected)
            #expect(launches == 1)
            #expect(session.presentedModelLabel == "local/writer")
            #expect(session.presentedThinkingLevel == .high)
            await worker.acceptPrompt()
        } catch {
            await session.shutdown()
            throw error
        }
        await session.shutdown()
    }

    @Test func rejectedLaunchModelKeepsTheDraftAndDoesNotSendWithAnotherModel() async throws {
        let worker = ConversationWorker(generation: 1, sessionFile: nil, rejectsModelChange: true)
        let session = SessionCoordinator(state: .init(workingDirectory: FileManager.default.temporaryDirectory)) { _, _ in
            worker
        }
        do {
            try await session.chooseModel(.init(provider: "missing", modelID: "writer"))
            session.draftText = "Do not send on another model"
            session.submitDraft()
            await session.waitForLaunch()

            #expect(await worker.commands == [.getState, .setModel(provider: "missing", modelId: "writer")])
            #expect(session.state.workerPhase == .ready)
            #expect(session.state.lastError?.contains("Your message wasn’t sent.") == true)
            #expect(session.draftText == "Do not send on another model")
            #expect(session.presentedModelLabel != "missing/writer")
        } catch {
            await session.shutdown()
            throw error
        }
        await session.shutdown()
    }

    private func savedConversation(in root: URL, workspace: URL) throws -> URL {
        let timestamp = "2026-01-01T00:00:00.000Z"
        let records: [[String: Any]] = [
            ["type": "session", "version": 3, "id": "session-fixture", "timestamp": timestamp, "cwd": workspace.path],
            ["type": "message", "id": "seed", "parentId": NSNull(), "timestamp": timestamp,
             "message": ["role": "user", "content": "Existing saved turn", "timestamp": 1_767_225_600_000]]
        ]
        let file = root.appending(path: "saved.jsonl")
        var body = Data()
        for record in records {
            body.append(try JSONSerialization.data(withJSONObject: record))
            body.append(10)
        }
        try body.write(to: file)
        return file
    }

    private static func isHello(_ row: TimelineRow) -> Bool {
        guard case let .bashExecution(command, output, exitCode, _, _, _) = row.content else { return false }
        return command == "echo hello-red-eye" && output.contains("hello-red-eye") && exitCode == 0
    }

    private func eventually(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !(await predicate()) {
            try #require(ContinuousClock.now < deadline, "Timed out waiting for the conversation")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func update(_ text: String) throws -> PiRPCEvent {
        let record = try PiRPCInboundRecord.decode(line: """
            {"type":"message_update","message":{"role":"assistant"},"assistantMessageEvent":{"type":"text_delta","contentIndex":0,"delta":"\(text)"}}
            """)
        guard case let .event(event) = record else { throw CancellationError() }
        return event
    }
}

private actor ConversationWorker: PiRPCWorkerClient {
    static let file = URL(fileURLWithPath: "/mock/saved.jsonl")
    nonisolated let generation: WorkerGeneration
    nonisolated let events: AsyncStream<PiRPCWorkerEvent>
    private let stream: AsyncStream<PiRPCWorkerEvent>.Continuation
    private let sessionFile: URL?
    private let model: ModelOption?
    private let rejectsModelChange: Bool
    private var holdGetEntries: Bool
    private let entries: [JSONValue]
    private let leafId: String
    private var prompt: CheckedContinuation<PiRPCResponse, Error>?
    private var heldGetEntries: CheckedContinuation<PiRPCResponse, Error>?
    private(set) var commands: [PiRPCCommand] = []
    private(set) var answers: [ExtensionUIResponse] = []
    private(set) var promptCount = 0
    private(set) var getEntriesCount = 0

    init(
        generation: UInt64,
        sessionFile: URL? = ConversationWorker.file,
        holdGetEntries: Bool = false,
        entries: [JSONValue] = [
            .object(["id": .string("saved"), "type": .string("message"), "message": .object([
                "role": .string("user"), "content": .string("Initial turn")
            ])])
        ],
        leafId: String = "saved",
        model: ModelOption? = nil,
        rejectsModelChange: Bool = false
    ) {
        self.model = model
        self.rejectsModelChange = rejectsModelChange
        self.generation = WorkerGeneration(rawValue: generation)
        self.sessionFile = sessionFile
        self.holdGetEntries = holdGetEntries
        self.entries = entries
        self.leafId = leafId
        (events, stream) = AsyncStream.makeStream()
    }

    func send(_ command: PiRPCCommand, timeout: Duration?) async throws -> PiRPCResponse {
        commands.append(command)
        switch command {
        case .getState:
            var payload: [String: JSONValue] = [
                "sessionId": .string("saved"), "thinkingLevel": .string("off"),
                "isStreaming": .bool(false), "isCompacting": .bool(false), "autoCompactionEnabled": .bool(true),
                "steeringMode": .string("one-at-a-time"), "followUpMode": .string("one-at-a-time"),
                "messageCount": .number(0), "pendingMessageCount": .number(0)
            ]
            if let sessionFile {
                payload["sessionFile"] = .string(sessionFile.path)
            }
            if let model {
                payload["model"] = .object(["provider": .string(model.provider), "id": .string(model.modelID)])
            }
            return PiRPCResponse(success: true, data: .object(payload))
        case let .setModel(provider, modelId):
            if rejectsModelChange { return PiRPCResponse(success: false, error: "Model not found") }
            return PiRPCResponse(success: true, data: .object(["provider": .string(provider), "id": .string(modelId)]))
        case .getAvailableThinkingLevels:
            return PiRPCResponse(success: true, data: .object(["levels": .array([.string("off"), .string("high")])]))
        case .prompt:
            promptCount += 1
            return try await withCheckedThrowingContinuation { prompt = $0 }
        case .clearQueue:
            emit(.agentSettled(aborted: false))
            return PiRPCResponse(success: true, data: .object(["steering": .array([]), "followUp": .array([.string("undelivered")])]))
        case .getEntries:
            getEntriesCount += 1
            if holdGetEntries {
                return try await withCheckedThrowingContinuation { heldGetEntries = $0 }
            }
            return PiRPCResponse(success: true, data: .object(["leafId": .string(leafId), "entries": .array(entries)]))
        default:
            return PiRPCResponse(success: true)
        }
    }

    func setHoldGetEntries(_ hold: Bool) { holdGetEntries = hold }
    func sendExtensionUIResponse(_ response: ExtensionUIResponse) { answers.append(response) }
    func emit(_ event: PiRPCEvent) { stream.yield(.inbound(.event(event))) }
    func emitFramingError(_ error: JSONLFramerError) { stream.yield(.framingError(error)) }
    func request(_ request: ExtensionUIRequest) { stream.yield(.inbound(.extensionUIRequest(request))) }

    func acceptPrompt() {
        prompt?.resume(returning: PiRPCResponse(success: true, data: .object(["disposition": .string("started")])))
        prompt = nil
    }

    func crash() { finish(unexpected: true) }
    func shutdown() { finish(unexpected: false) }

    private func finish(unexpected: Bool) {
        prompt?.resume(throwing: PiRPCWorkerError.unknownOutcome(commandId: "wire-id", commandType: "prompt"))
        prompt = nil
        heldGetEntries?.resume(throwing: CancellationError())
        heldGetEntries = nil
        stream.yield(.terminated(exitCode: unexpected ? 1 : 0, unexpected: unexpected))
        stream.finish()
    }
}
