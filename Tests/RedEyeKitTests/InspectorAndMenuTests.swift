import Foundation
@testable import RedEyeKit
import Testing

@MainActor
struct InspectorAndMenuTests {
    @Test func inspectorRejectsLateResultsFromThePreviousWorktree() async throws {
        let pending = LookupGate()
        let first = WorkspaceLookupContext(sessionHandle: SessionHandle(), directoryPath: "/first")
        let second = WorkspaceLookupContext(sessionHandle: first.sessionHandle, directoryPath: "/second")
        let inspector = WindowInspector(loadGit: { context, _ in
            if context == first { await pending.wait() }
            return GitCommitsLookupResult(context: context, state: context == first ? .notAGitRepository : .noCommitsYet)
        })
        let old = try #require(inspector.refreshGit(for: first))
        await pending.waitUntilStarted()
        let new = try #require(inspector.refreshGit(for: second))
        await new.value
        pending.finish()
        await old.value
        #expect(inspector.git == .noCommitsYet)
    }

    @Test func inspectorRejectsLatePullRequestsAfterSelectionChanges() async throws {
        let pending = LookupGate()
        let first = WorkspaceLookupContext(sessionHandle: SessionHandle(), directoryPath: "/repo")
        let second = WorkspaceLookupContext(sessionHandle: SessionHandle(), directoryPath: "/repo")
        let inspector = WindowInspector(loadRevision: { context in
            let snapshot = GitWorkspaceSnapshot(context: context, repositoryRootPath: context.directoryPath,
                                                branch: .branch("main"), headSHA: "abcde", remoteURL: nil,
                                                commits: [], hasMoreCommits: false)
            return GitCommitsLookupResult(context: context, state: .loaded(snapshot))
        }, loadPR: { snapshot in
            await pending.wait()
            return PullRequestLookupResponse(context: snapshot.context, state: .missingClient)
        })
        let old = try #require(inspector.lookupPullRequests(for: first))
        await pending.waitUntilStarted()
        inspector.select(second)
        pending.finish()
        await old.value
        #expect(inspector.pullRequests == .notChecked)
        #expect(inspector.git == nil)
    }

    @Test func pullRequestsFromAChangedHeadAreNotPublished() async throws {
        let pending = LookupGate()
        let context = WorkspaceLookupContext(sessionHandle: SessionHandle(), directoryPath: "/repo")
        let revision = WorktreeRevision()
        let inspector = WindowInspector(loadRevision: { context in
            let snapshot = GitWorkspaceSnapshot(context: context, repositoryRootPath: context.directoryPath,
                                                branch: .branch("main"), headSHA: revision.head, remoteURL: nil,
                                                commits: [], hasMoreCommits: false)
            return GitCommitsLookupResult(context: context, state: .loaded(snapshot))
        }, loadPR: { snapshot in
            await pending.wait()
            return PullRequestLookupResponse(context: snapshot.context, state: .noMatch(host: "github.com", checkedAt: Date()))
        })
        let lookup = try #require(inspector.lookupPullRequests(for: context))
        await pending.waitUntilStarted()
        revision.head = "new"
        pending.finish()
        await lookup.value
        #expect(inspector.pullRequests == .notChecked)
        #expect(inspector.checkedAt == nil)
    }

    @Test func dormantWorkspaceDoesNotStartInspectorCommandsOrPi() async {
        let registry = SessionRegistry { _, _ in
            Issue.record("Dormant inspector started Pi")
            throw CancellationError()
        }
        let handle = SessionHandle()
        _ = registry.coordinator(for: handle, workingDirectory: FileManager.default.temporaryDirectory)
        let window = WindowState(preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let inspector = WindowInspector(loadGit: { _, _ in
            Issue.record("Dormant inspector started Git")
            throw CancellationError()
        }, loadRevision: { _ in
            Issue.record("Dormant inspector queried Git metadata")
            throw CancellationError()
        }, loadPR: { _ in
            Issue.record("Dormant inspector started gh")
            throw CancellationError()
        })
        #expect(window.workspaceExists)
        #expect(window.inspectorContext == nil)
        await inspector.refreshGit(for: window.inspectorContext)?.value
        await inspector.lookupPullRequests(for: window.inspectorContext)?.value
        #expect(window.session.controls.workerPhase == .dormant)
        #expect(!window.canInspectPi)
    }

    @Test(arguments: [true, false])
    func activatingSavedPreviewEnablesInspectorOnlyForExistingWorkspace(workspaceExists: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = workspaceExists ? root : root.appending(path: "missing", directoryHint: .isDirectory)
        let file = root.appending(path: "saved.jsonl")
        let header = try JSONEncoder().encode(["type": "session", "id": "saved", "cwd": directory.path])
        try (header + Data("\n".utf8)).write(to: file)
        let row = LibraryConversationRow(
            identity: .saved(profileRoot: root.path, canonicalFilePath: file.path),
            sessionFile: file, title: "Saved Preview", status: .saved, lastUpdated: .distantPast
        )
        let registry = SessionRegistry { _, _ in
            Issue.record("Activating a saved preview started Pi")
            throw CancellationError()
        }
        let window = WindowState(preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        #expect(window.inspectorContext == nil)

        await window.activateLibraryRow(row)

        #expect(window.isSelected(row))
        #expect(window.session.controls.workingDirectory?.path == directory.path)
        #expect(window.session.controls.workerPhase == .dormant)
        #expect(!window.session.ownsWorker)
        let expectedContext = WorkspaceLookupContext(
            sessionHandle: window.activeDraftHandle, directoryPath: directory.path, sessionID: "saved"
        )
        #expect(window.inspectorContext == (workspaceExists ? expectedContext : nil))
    }

    @Test func treeFiltersSearchAndRetainsFoldBoundaries() throws {
        let data = Data(#"{"tree":[{"entry":{"id":"u","type":"message","message":{"role":"user","content":"question"}},"children":[{"entry":{"id":"a","type":"message","message":{"role":"assistant","content":[{"type":"text","text":"answer"}]}},"children":[],"label":"bookmark"},{"entry":{"id":"t","type":"message","message":{"role":"toolResult","content":"tool output"}},"children":[]},{"entry":{"id":"s","type":"model_change"},"children":[]}]}],"leafId":"a"}"#.utf8)
        let tree = try JSONDecoder().decode(SessionTreeResult.self, from: data)
        let browser = SessionTreeProjection(tree)
        let expected: [(SessionTreeFilter, [String])] = [
            (.default, ["u", "a", "t"]), (.noTools, ["u", "a"]), (.userOnly, ["u"]),
            (.labeledOnly, ["a"]), (.all, ["u", "a", "t", "s"])
        ]
        for (filter, ids) in expected {
            #expect(browser.rows(filter: filter, query: "", folded: []).map(\.id) == ids)
        }
        #expect(browser.rows(filter: .all, query: "", folded: ["u"]).map(\.id) == ["u"])
        let matches = browser.rows(filter: .all, query: "bookmark", folded: ["u"])
        #expect(matches.map(\.id) == ["a"])
        #expect(matches.first?.isLeaf == true)
    }

    @Test func handoffClosesWriterBeforeReleasingCommandAndWarnsForEphemeralSessions() async throws {
        let gate = LookupGate()
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let file = directory.appending(path: "red-eye-handoff-\(UUID().uuidString).jsonl")
        try Data().write(to: file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file) }
        let worker = InspectorTestWorker(shutdownGate: gate, file: file)
        let registry = SessionRegistry { _, _ in worker }
        let window = WindowState(preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let session = window.openSavedSession(sessionFile: file, workingDirectory: directory)
        await session.waitForLaunch()
        #expect(session.ownsWorker)
        let pendingHandoff = window.makeHandoff(.tree)
        guard let handoff = pendingHandoff else {
            gate.skip()
            await registry.shutdownAllWorkers()
            Issue.record("Could not build the active conversation handoff")
            return
        }
        #expect(handoff.plan.requiresClosingGUIWriter)
        #expect(handoff.plan.sessionFile == file)
        #expect(handoff.plan.workingDirectory.path == directory.path)
        #expect(handoff.readyCommand == nil)
        let preparation = Task { await handoff.prepare() }
        await gate.waitUntilStarted()
        #expect(handoff.readyCommand == nil)
        gate.finish()
        await preparation.value
        #expect(handoff.readyCommand == handoff.plan.commandDisplay)
        #expect(!session.ownsWorker)
        window.newTemporaryConversation()
        window.selectedWorkspacePath = directory.path
        let ephemeral = try #require(window.makeHandoff(.open))
        #expect(ephemeral.plan.warnings.contains { $0.contains("ephemeral") })
        #expect(ephemeral.plan.sessionFile == nil)
    }

    @Test func commandsAndQuitSummaryDistinguishDraftsFromActiveWorkers() async throws {
        let worker = InspectorTestWorker()
        let registry = SessionRegistry { _, _ in worker }
        let window = WindowState(draftText: "unsent", preferencesStore: nil, sessionRegistry: registry)
        #expect(window.canSendComposer)
        #expect(!window.canModifyBinding)
        #expect(registry.quitConfirmationSummary().activeRuns == 0)
        #expect(registry.quitConfirmationSummary().unsentDrafts == 1)
        window.selectedWorkspacePath = "/tmp"
        window.session.submitDraft()
        await window.session.waitForLaunch()
        #expect(window.canInspectPi)
        #expect(!window.canModifyBinding)
        #expect(registry.quitConfirmationSummary().activeRuns == 1)
        #expect(registry.quitConfirmationSummary().unsentDrafts == 1)
        await registry.shutdownAllWorkers()
        #expect(registry.quitConfirmationSummary().activeRuns == 0)
    }

    @Test func inspectOutputReadsPersistedToolResultsAfterHistoryHydration() {
        let assistantRow = TimelineRow(
            id: .entry("assistant-1"),
            entryId: "assistant-1",
            content: .assistant(
                blocks: [
                    .text(id: "text-1", text: "Checking directory"),
                    .toolCall(id: "block-1", toolCallId: "call-1", name: "bash", argumentsText: "{\"command\":\"ls\"}", arguments: nil)
                ],
                isStreaming: false,
                stopReason: "toolUse",
                errorMessage: nil
            )
        )
        let resultRow = TimelineRow(
            id: .entry("result-1"),
            entryId: "result-1",
            parentId: "assistant-1",
            content: .toolResult(
                toolCallId: "call-1",
                toolName: "bash",
                content: [.text(id: "res-1", text: "persisted output line")],
                isError: false,
                details: nil,
                nestedCalls: nil
            )
        )
        let hydratedState = SessionState(tools: [:], authoritativeRows: [assistantRow, resultRow])
        let persisted = transcriptOutputText(for: assistantRow, rows: hydratedState.timelineRows, tools: hydratedState.tools)
        #expect(persisted == "persisted output line")

        let liveAssistantRow = TimelineRow(
            id: .stream("assistant-2"),
            content: .assistant(
                blocks: [.toolCall(id: "block-2", toolCallId: "call-2", name: "read", argumentsText: "a.txt", arguments: nil)],
                isStreaming: true,
                stopReason: nil,
                errorMessage: nil
            )
        )
        let liveTool = ToolCallItem(toolCallId: "call-2", toolName: "read", argsSummary: "a.txt", output: "live output")
        let liveState = SessionState(tools: ["call-2": liveTool], authoritativeRows: [])
        let live = transcriptOutputText(for: liveAssistantRow, rows: liveState.timelineRows, tools: liveState.tools)
        #expect(live == "live output")
    }

    @Test func contextMeterClassifiesThresholdsAndClampsRatios() {
        let unknown = ContextMeterMetrics(percent: nil)
        #expect(unknown.level == .unknown)
        #expect(unknown.clampedFraction == nil)

        let nanValue = ContextMeterMetrics(percent: .nan)
        #expect(nanValue.level == .unknown)
        #expect(nanValue.clampedFraction == nil)

        let negative = ContextMeterMetrics(percent: -12)
        #expect(negative.level == .normal)
        #expect(negative.clampedFraction == 0)

        let zero = ContextMeterMetrics(percent: 0)
        #expect(zero.level == .normal)
        #expect(zero.clampedFraction == 0)

        let justBelowElevated = ContextMeterMetrics(percent: 69.9)
        #expect(justBelowElevated.level == .normal)
        #expect(abs((justBelowElevated.clampedFraction ?? -1) - 0.699) < 0.0001)

        let elevatedStart = ContextMeterMetrics(percent: 70)
        #expect(elevatedStart.level == .elevated)
        #expect(elevatedStart.clampedFraction == 0.70)

        let elevatedEnd = ContextMeterMetrics(percent: 85)
        #expect(elevatedEnd.level == .elevated)
        #expect(elevatedEnd.clampedFraction == 0.85)

        let criticalStart = ContextMeterMetrics(percent: 85.1)
        #expect(criticalStart.level == .critical)
        #expect(criticalStart.clampedFraction == 0.851)

        let overFull = ContextMeterMetrics(percent: 140)
        #expect(overFull.level == .critical)
        #expect(overFull.clampedFraction == 1)

        let snapshotEmpty = ContextMeterMetrics(snapshot: .empty)
        #expect(snapshotEmpty.level == .unknown)
        #expect(snapshotEmpty.clampedFraction == nil)

        let snapshotElevated = ContextMeterMetrics(snapshot: ContextUsageSnapshot(usedTokens: 80, contextWindow: 100))
        #expect(snapshotElevated.level == .elevated)
        #expect(snapshotElevated.clampedFraction == 0.8)
    }

    @Test(arguments: [
        (nil as Double?, "—"), (0, "0%"), (19.6, "20%"), (140, "100%")
    ])
    func contextGaugeDistinguishesUnknownFromEmpty(percent: Double?, label: String) {
        #expect(ContextMeterMetrics(percent: percent).percentLabel == label)
    }

    @Test func usageBarSharesItsWidthAcrossInputOutputAndBothCacheCounts() throws {
        let proportions = try #require(TokenProportions(input: 20, output: 10, cacheRead: 50, cacheWrite: 20))
        #expect(proportions.input == 0.2)
        #expect(proportions.output == 0.1)
        #expect(proportions.cache == 0.7)
    }

    @Test func usageBarOmitsEmptySamplesAndDoesNotOverflowLargeTokenCounts() throws {
        #expect(TokenProportions(input: 0, output: 0, cacheRead: 0, cacheWrite: 0) == nil)
        let proportions = try #require(TokenProportions(input: -1, output: 0, cacheRead: .max, cacheWrite: .max))
        #expect(proportions.input == 0)
        #expect(proportions.output == 0)
        #expect(proportions.cache == 1)
    }

    @Test func pullRequestBadgeMapsStatesToLabelsAndTones() {
        let open = PullRequestBadgeAppearance(state: .open)
        #expect(open.label == "Open")
        #expect(open.tone == .green)

        let draft = PullRequestBadgeAppearance(state: .draft)
        #expect(draft.label == "Draft")
        #expect(draft.tone == .gray)

        let openDraft = PullRequestBadgeAppearance(state: .open, isDraft: true)
        #expect(openDraft.label == "Draft")
        #expect(openDraft.tone == .gray)

        let merged = PullRequestBadgeAppearance(state: .merged)
        #expect(merged.label == "Merged")
        #expect(merged.tone == .purple)

        let closed = PullRequestBadgeAppearance(state: .closed)
        #expect(closed.label == "Closed")
        #expect(closed.tone == .red)
    }

    @Test func inspectorSectionsPrioritizeWorkspaceAndCombinedContextUsage() {
        #expect(InspectorSection.allCases == [.workspace, .context, .git, .pullRequests])
        #expect(InspectorSection.allCases.map(\.rawValue) == [
            "Workspace",
            "Context & Usage",
            "Git Commits",
            "Pull Requests"
        ])
    }

    @Test func inspectorEmptyStateAndAutoSummarizeVisibilityTrackLiveSessionAndWorkspace() async throws {
        let worker = InspectorTestWorker()
        let registry = SessionRegistry { _, _ in worker }
        let window = WindowState(preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])

        #expect(window.showsInspectorEmptyState)
        #expect(!window.showsAutoSummarizeToggle)

        window.selectedWorkspacePath = "/tmp"
        #expect(!window.showsInspectorEmptyState)
        #expect(!window.showsAutoSummarizeToggle)

        window.draftText = "hello"
        window.session.submitDraft()
        await window.session.waitForLaunch()
        #expect(!window.showsInspectorEmptyState)
        #expect(window.showsAutoSummarizeToggle)

        await registry.shutdownAllWorkers()
    }

    @Test func treeProjectionUsesHumanBranchStatusLabels() throws {
        let data = Data(#"{"tree":[{"entry":{"id":"root","type":"message","message":{"role":"user","content":"start"}},"children":[{"entry":{"id":"active","type":"message","message":{"role":"assistant","content":[{"type":"text","text":"reply"}]}},"children":[]},{"entry":{"id":"alt","type":"message","message":{"role":"assistant","content":[{"type":"text","text":"other"}]}},"children":[]}]}],"leafId":"active"}"#.utf8)
        let tree = try JSONDecoder().decode(SessionTreeResult.self, from: data)
        let rows = SessionTreeProjection(tree).rows(filter: .all, query: "", folded: [])
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })

        #expect(byID["root"]?.branchStatusLabel == nil)
        #expect(byID["active"]?.branchStatusLabel == "Current")
        #expect(byID["alt"]?.branchStatusLabel == "Other branch")
    }

    @Test func terminalHandoffViewCopyUsesHumanPauseLanguage() {
        let plan = PiCLIHandoffService().buildTerminalHandoff(
            operation: .tree,
            workingDirectory: URL(fileURLWithPath: "/tmp/workspace", isDirectory: true),
            sessionFile: URL(fileURLWithPath: "/tmp/sessions/s1.jsonl", isDirectory: false)
        )
        let notice = TerminalHandoff.pauseNotice(for: plan)
        #expect(notice == "Red Eye will pause this session before handing it off to Terminal.")
        #expect(!notice.localizedCaseInsensitiveContains("writer"))
    }

    @Test func autoRetryStateStartsUnknownAndUpdatesWhenExplicitlyRecorded() {
        let application = RedEyeApplicationState.shared
        let first = WorkerGeneration(rawValue: 9_000_001)
        let second = WorkerGeneration(rawValue: 9_000_002)
        defer {
            application.autoRetryByGeneration[first] = nil
            application.autoRetryByGeneration[second] = nil
        }

        #expect(application.autoRetryEnabled(for: first) == nil)
        #expect(application.autoRetryEnabled(for: second) == nil)

        application.recordAutoRetry(true, for: first)
        #expect(application.autoRetryEnabled(for: first) == true)
        #expect(application.autoRetryEnabled(for: second) == nil)

        application.recordAutoRetry(false, for: first)
        #expect(application.autoRetryEnabled(for: first) == false)
        #expect(application.autoRetryEnabled(for: second) == nil)

        application.recordAutoRetry(true, for: second)
        #expect(application.autoRetryEnabled(for: first) == false)
        #expect(application.autoRetryEnabled(for: second) == true)
    }
}

@MainActor
private final class WorktreeRevision {
    var head = "initial"
}

@MainActor
private final class LookupGate {
    private var started = false
    private var skipped = false
    private var entered: CheckedContinuation<Void, Never>?
    private var completion: CheckedContinuation<Void, Never>?

    func wait() async {
        if skipped { return }
        await withCheckedContinuation { continuation in
            completion = continuation
            started = true
            entered?.resume()
            entered = nil
        }
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { entered = $0 }
    }

    func skip() { skipped = true }

    func finish() {
        completion?.resume()
        completion = nil
    }
}

private actor InspectorTestWorker: PiRPCWorkerClient {
    nonisolated let generation = WorkerGeneration(rawValue: 1)
    nonisolated let events: AsyncStream<PiRPCWorkerEvent>
    private let continuation: AsyncStream<PiRPCWorkerEvent>.Continuation
    private let shutdownGate: LookupGate?
    private let file: URL?

    init(shutdownGate: LookupGate? = nil, file: URL? = nil) {
        self.shutdownGate = shutdownGate
        self.file = file
        (events, continuation) = AsyncStream.makeStream()
    }

    func send(_ command: PiRPCCommand, timeout: Duration?) async throws -> PiRPCResponse {
        if command == .getState {
            return PiRPCResponse(success: true, data: .object([
                "sessionId": .string("test-session"), "sessionFile": file.map { .string($0.path) } ?? .null,
                "thinkingLevel": .string("off"),
                "isStreaming": .bool(true), "isCompacting": .bool(false), "autoCompactionEnabled": .bool(true),
                "steeringMode": .string("one-at-a-time"), "followUpMode": .string("one-at-a-time"),
                "messageCount": .number(0), "pendingMessageCount": .number(0)
            ]))
        }
        throw CancellationError()
    }

    func sendExtensionUIResponse(_ response: ExtensionUIResponse) async throws {}

    func shutdown() async {
        await shutdownGate?.wait()
        continuation.finish()
    }
}
