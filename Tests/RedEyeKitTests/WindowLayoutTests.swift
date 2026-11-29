import Foundation
import Testing
@testable import RedEyeKit

@Suite("WindowLayout Tests")
struct WindowLayoutTests {
    @Test("1280pt window shows both preferred panels inline")
    func wideWindowShowsBothInline() {
        let prefs = AppPreferences(
            showConversations: true,
            conversationsWidth: 250,
            showSessionInfo: true,
            sessionInfoWidth: 290
        )

        let layout = WindowLayoutPolicy.resolve(
            windowWidth: 1280,
            preferences: prefs,
            lastExplicitlyShownPanel: nil
        )

        #expect(layout.conversations == .inline)
        #expect(layout.sessionInfo == .inline)
        #expect(layout.conversationsWidth == 250)
        #expect(layout.sessionInfoWidth == 290)
    }

    @Test("Narrowing hides session info first, then conversations, protecting 480pt center")
    func narrowingHidesInspectorThenLibrary() {
        let prefs = AppPreferences(
            showConversations: true,
            conversationsWidth: 250,
            showSessionInfo: true,
            sessionInfoWidth: 290
        )

        let medium = WindowLayoutPolicy.resolve(
            windowWidth: 900,
            preferences: prefs,
            lastExplicitlyShownPanel: nil
        )
        #expect(medium.conversations == .inline)
        #expect(medium.sessionInfo == .collapsed)

        let narrow = WindowLayoutPolicy.resolve(
            windowWidth: 650,
            preferences: prefs,
            lastExplicitlyShownPanel: nil
        )
        #expect(narrow.conversations == .collapsed)
        #expect(narrow.sessionInfo == .collapsed)
    }

    @Test("Growing window back restores both inline panels")
    func growingRestoresBothPanels() {
        let prefs = AppPreferences(
            showConversations: true,
            conversationsWidth: 250,
            showSessionInfo: true,
            sessionInfoWidth: 290
        )

        let narrow = WindowLayoutPolicy.resolve(
            windowWidth: 650,
            preferences: prefs,
            lastExplicitlyShownPanel: nil
        )
        #expect(narrow.conversations == .collapsed)
        #expect(narrow.sessionInfo == .collapsed)

        let restored = WindowLayoutPolicy.resolve(
            windowWidth: 1280,
            preferences: prefs,
            lastExplicitlyShownPanel: nil
        )
        #expect(restored.conversations == .inline)
        #expect(restored.sessionInfo == .inline)
    }

    @Test("Explicitly showing a panel when narrow prioritizes it or uses overlay")
    func explicitShowWhenNarrowPrioritizesOrOverlays() {
        let prefs = AppPreferences(
            showConversations: true,
            conversationsWidth: 250,
            showSessionInfo: true,
            sessionInfoWidth: 290
        )

        let mediumPrioritized = WindowLayoutPolicy.resolve(
            windowWidth: 900,
            preferences: prefs,
            lastExplicitlyShownPanel: .sessionInfo
        )
        #expect(mediumPrioritized.sessionInfo == .inline)
        #expect(mediumPrioritized.conversations == .collapsed)

        let veryNarrowOverlay = WindowLayoutPolicy.resolve(
            windowWidth: 650,
            preferences: prefs,
            lastExplicitlyShownPanel: .sessionInfo
        )
        #expect(veryNarrowOverlay.sessionInfo == .overlay)
        #expect(veryNarrowOverlay.conversations == .collapsed)

        let veryNarrowConversationsOverlay = WindowLayoutPolicy.resolve(
            windowWidth: 650,
            preferences: prefs,
            lastExplicitlyShownPanel: .conversations
        )
        #expect(veryNarrowConversationsOverlay.conversations == .overlay)
        #expect(veryNarrowConversationsOverlay.sessionInfo == .collapsed)
    }

    @MainActor
    @Test("WindowState toggling panels preserves draft text and returns focus to composer")
    func windowStateTogglingPreservesDraftAndResetsFocus() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyeWindowStateTests-\(UUID().uuidString)", isDirectory: true)
        let store = PreferencesStore(fileURL: tempDir.appendingPathComponent("prefs.json"))
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = WindowState(
            preferences: AppPreferences(showConversations: true, showSessionInfo: true),
            preferencesStore: store,
            windowWidth: 1280,
            sessionRegistry: SessionRegistry()
        )
        state.draftText = "Unsent prompt text"
        state.focusTarget = .conversations

        state.toggleConversations()
        #expect(state.effectiveLayout.conversations == .collapsed)
        #expect(state.draftText == "Unsent prompt text")
        #expect(state.focusTarget == .composer)

        state.focusTarget = .sessionInfo
        state.toggleSessionInfo()
        #expect(state.effectiveLayout.sessionInfo == .collapsed)
        #expect(state.draftText == "Unsent prompt text")
        #expect(state.focusTarget == .composer)

        state.toggleConversations()
        #expect(state.effectiveLayout.conversations == .inline)
        #expect(state.draftText == "Unsent prompt text")
    }

    @MainActor
    @Test("Window actions leave the hidden inspector uninitialized until explicitly revealed")
    func hiddenInspectorIsNotInitializedByWindowActions() throws {
        let state = WindowState(
            preferences: AppPreferences(showSessionInfo: false),
            preferencesStore: nil,
            sessionRegistry: SessionRegistry()
        )
        #expect(state.presentedInspector == nil)

        state.draftText = "Unsent prompt"
        state.newConversation()
        state.selectedWorkspacePath = FileManager.default.temporaryDirectory.path
        state.openRepository()
        #expect(state.presentedInspector == nil)
        #expect(state.session.controls.workerPhase == .dormant)

        state.revealInspector(.git)
        let inspector = try #require(state.presentedInspector)
        #expect(state.effectiveLayout.sessionInfo != .collapsed)
        #expect(inspector.sections.contains(.git))
        #expect(!inspector.isLoadingGit)
    }

    @MainActor
    @Test("WindowState narrowing does not mutate saved user visibility preferences")
    func narrowingDoesNotMutateSavedPreferences() {
        let state = WindowState(
            preferences: AppPreferences(showConversations: true, showSessionInfo: true),
            preferencesStore: nil,
            windowWidth: 1280,
            sessionRegistry: SessionRegistry()
        )

        state.windowWidth = 650
        #expect(state.effectiveLayout.conversations == .collapsed)
        #expect(state.effectiveLayout.sessionInfo == .collapsed)
        #expect(state.preferences.showConversations == true)
        #expect(state.preferences.showSessionInfo == true)

        state.windowWidth = 1280
        #expect(state.effectiveLayout.conversations == .inline)
        #expect(state.effectiveLayout.sessionInfo == .inline)
    }

    @MainActor
    @Test("WindowState newConversation preserves non-empty prior drafts and switching restores exact text")
    func newConversationPreservesDraftsAndSwitchingRestoresText() {
        let state = WindowState(preferencesStore: nil, windowWidth: 1280, sessionRegistry: SessionRegistry())
        let firstHandle = state.activeDraftHandle
        state.draftText = "First unsent prompt"

        state.newConversation()
        let secondHandle = state.activeDraftHandle
        #expect(secondHandle != firstHandle)
        #expect(state.draftText.isEmpty)
        #expect(state.drafts.count == 2)
        #expect(state.drafts.first(where: { $0.handle == firstHandle })?.text == "First unsent prompt")

        state.draftText = "Second unsent prompt"
        state.newConversation()
        let thirdHandle = state.activeDraftHandle
        #expect(thirdHandle != secondHandle)
        #expect(state.draftText.isEmpty)
        #expect(state.drafts.count == 3)

        state.newConversation()
        #expect(state.activeDraftHandle == thirdHandle)
        #expect(state.drafts.count == 3)

        state.selectDraft(firstHandle)
        #expect(state.activeDraftHandle == firstHandle)
        #expect(state.draftText == "First unsent prompt")

        state.selectDraft(secondHandle)
        #expect(state.activeDraftHandle == secondHandle)
        #expect(state.draftText == "Second unsent prompt")
    }

    @MainActor
    @Test("WindowState updatePanelWidth clamps and persists without redundant writes")
    func updatePanelWidthClampsAndPersistsWithoutRedundantWrites() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyePanelWidthTests-\(UUID().uuidString)", isDirectory: true)
        let prefsURL = tempDir.appendingPathComponent("preferences.json")
        let store = PreferencesStore(fileURL: prefsURL)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = WindowState(
            preferences: AppPreferences(conversationsWidth: 250, sessionInfoWidth: 290),
            preferencesStore: store,
            windowWidth: 1280,
            sessionRegistry: SessionRegistry()
        )

        state.updatePanelWidth(panel: .conversations, width: 280)
        #expect(state.preferences.conversationsWidth == 280)
        #expect(store.load().conversationsWidth == 280)

        try FileManager.default.removeItem(at: prefsURL)
        state.updatePanelWidth(panel: .conversations, width: 280)
        #expect(!FileManager.default.fileExists(atPath: prefsURL.path))

        state.updatePanelWidth(panel: .conversations, width: 100)
        #expect(state.preferences.conversationsWidth == AppPreferences.conversationsWidthRange.lowerBound)
        #expect(store.load().conversationsWidth == AppPreferences.conversationsWidthRange.lowerBound)

        state.updatePanelWidth(panel: .conversations, width: 500)
        #expect(state.preferences.conversationsWidth == AppPreferences.conversationsWidthRange.upperBound)
        #expect(store.load().conversationsWidth == AppPreferences.conversationsWidthRange.upperBound)

        state.updatePanelWidth(panel: .sessionInfo, width: 100)
        #expect(state.preferences.sessionInfoWidth == AppPreferences.sessionInfoWidthRange.lowerBound)
        #expect(store.load().sessionInfoWidth == AppPreferences.sessionInfoWidthRange.lowerBound)

        state.updatePanelWidth(panel: .sessionInfo, width: 600)
        #expect(state.preferences.sessionInfoWidth == AppPreferences.sessionInfoWidthRange.upperBound)
        #expect(store.load().sessionInfoWidth == AppPreferences.sessionInfoWidthRange.upperBound)
    }

    @MainActor
    @Test("Shared SessionRegistry rebinds recreated WindowState and deduplicates saved sessions")
    func sharedSessionRegistryRebindsAndDeduplicates() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyeRegistryTests-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionFile = root.appendingPathComponent("saved.jsonl")
        try Data("{\"type\":\"session\",\"version\":3,\"id\":\"shared-session\",\"timestamp\":\"2026-01-01T00:00:00.000Z\",\"cwd\":\"\(workspace.path)\"}\n".utf8)
            .write(to: sessionFile)
        let canonicalFile = SessionRegistry.canonicalSessionFileURL(sessionFile)
        let symlinkFile = root.appendingPathComponent("alias.jsonl")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: sessionFile)

        var launches = 0
        let worker = RegistryTestWorker(generation: 1, sessionFile: canonicalFile)
        let registry = SessionRegistry { _, _ in
            launches += 1
            return worker
        }

        let firstWindow = WindowState(preferencesStore: nil, windowWidth: 1280, sessionRegistry: registry)
        let firstSession = firstWindow.openSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        defer { Task { await firstSession.shutdown() } }

        let deadline = ContinuousClock.now + .seconds(5)
        while firstSession.state.workerPhase != .ready {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }

        firstWindow.draftText = "Keep unsent draft"
        #expect(firstWindow.conversationActivity.isEmpty)
        await worker.emit(.extensionUIRequest(.setTitle(id: "title", title: "Review the changes")))
        await worker.emit(.extensionUIRequest(.confirm(id: "dlg-1", title: "Confirm", message: "Proceed?", timeout: nil)))
        while firstSession.state.blockingDialogs.count != 1 {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(launches == 1)

        let secondWindow = WindowState(preferencesStore: nil, windowWidth: 1280, sessionRegistry: registry)
        #expect(secondWindow.session === firstSession)
        #expect(secondWindow.draftText == "Keep unsent draft")
        #expect(secondWindow.selectedConversationTitle == "Review the changes")
        #expect(secondWindow.conversationActivity == "Needs Input")
        #expect(secondWindow.session.state.blockingDialogs.count == 1)
        #expect(secondWindow.session.state.timelineRows == firstSession.state.timelineRows)

        let reopened = secondWindow.openSavedSession(sessionFile: symlinkFile, workingDirectory: workspace)
        #expect(reopened === firstSession)
        #expect(secondWindow.session === firstSession)
        #expect(launches == 1)
        #expect(secondWindow.draftText == "Keep unsent draft")
        #expect(secondWindow.session.state.blockingDialogs.count == 1)

        await firstSession.shutdown()
    }

    @MainActor
    @Test("WindowState syncs displayedHandles union across windows and unregisters on deinit")
    func windowStateDisplayedHandlesUnionAndDeinit() async throws {
        let registry = SessionRegistry()
        var firstWindow: WindowState? = WindowState(preferencesStore: nil, windowWidth: 1280, sessionRegistry: registry)
        let handleA = try #require(firstWindow?.activeDraftHandle)
        #expect(registry.displayedHandles == [handleA])

        firstWindow?.draftText = "Draft A"
        firstWindow?.newConversation()
        let handleB = try #require(firstWindow?.activeDraftHandle)
        #expect(handleB != handleA)
        #expect(registry.displayedHandles == [handleB])

        var secondWindow: WindowState? = WindowState(preferencesStore: nil, windowWidth: 1280, sessionRegistry: registry)
        secondWindow?.selectDraft(handleA)
        #expect(registry.displayedHandles == [handleA, handleB])

        secondWindow = nil
        let deadline = ContinuousClock.now + .seconds(2)
        while registry.displayedHandles != [handleB] {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }

        firstWindow = nil
        while !registry.displayedHandles.isEmpty {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("WindowState formats navigation subtitle from workspace and activity")
    func navigationSubtitleFormatting() {
        let home = NSHomeDirectory()
        let projectPath = "\(home)/Projects/web"

        #expect(
            WindowState.formatNavigationSubtitle(workspacePath: projectPath, activity: "", isStarting: false)
                == "~/Projects/web"
        )
        #expect(
            WindowState.formatNavigationSubtitle(workspacePath: projectPath, activity: "Retrying", isStarting: false)
                == "~/Projects/web · Retrying"
        )
        #expect(
            WindowState.formatNavigationSubtitle(workspacePath: projectPath, activity: "", isStarting: true)
                == "~/Projects/web · Starting…"
        )
        #expect(
            WindowState.formatNavigationSubtitle(workspacePath: nil, activity: "Needs Input", isStarting: false)
                == "Needs Input"
        )
        #expect(
            WindowState.formatNavigationSubtitle(workspacePath: nil, activity: "", isStarting: true)
                == "Starting…"
        )
        #expect(
            WindowState.formatNavigationSubtitle(workspacePath: nil, activity: "", isStarting: false)
                == ""
        )
    }

    @Test("On-demand workspace banner is hidden for ready session with valid workspace and shown when attention needed")
    func workspaceBannerVisibilityPredicate() {
        #expect(
            !WindowState.shouldShowWorkspaceBanner(
                canChooseWorkspace: false,
                hasWorkspace: true,
                canResume: false,
                hasMissingWorkspace: false,
                isTemporary: false,
                workerPhase: .ready
            )
        )
        #expect(
            !WindowState.shouldShowWorkspaceBanner(
                canChooseWorkspace: true,
                hasWorkspace: true,
                canResume: false,
                hasMissingWorkspace: false,
                isTemporary: false,
                workerPhase: .dormant
            )
        )
        #expect(
            WindowState.shouldShowWorkspaceBanner(
                canChooseWorkspace: true,
                hasWorkspace: false,
                canResume: false,
                hasMissingWorkspace: false,
                isTemporary: false,
                workerPhase: .dormant
            )
        )
        #expect(
            WindowState.shouldShowWorkspaceBanner(
                canChooseWorkspace: false,
                hasWorkspace: true,
                canResume: true,
                hasMissingWorkspace: false,
                isTemporary: false,
                workerPhase: .dormant
            )
        )
        #expect(
            WindowState.shouldShowWorkspaceBanner(
                canChooseWorkspace: false,
                hasWorkspace: true,
                canResume: false,
                hasMissingWorkspace: true,
                isTemporary: false,
                workerPhase: .dormant
            )
        )
        #expect(
            WindowState.shouldShowWorkspaceBanner(
                canChooseWorkspace: false,
                hasWorkspace: true,
                canResume: false,
                hasMissingWorkspace: false,
                isTemporary: true,
                workerPhase: .ready
            )
        )
        #expect(
            WindowState.shouldShowWorkspaceBanner(
                canChooseWorkspace: false,
                hasWorkspace: true,
                canResume: false,
                hasMissingWorkspace: false,
                isTemporary: false,
                workerPhase: .starting
            )
        )
    }
}

private actor RegistryTestWorker: PiRPCWorkerClient {
    nonisolated let generation: WorkerGeneration
    nonisolated let events: AsyncStream<PiRPCWorkerEvent>
    private let stream: AsyncStream<PiRPCWorkerEvent>.Continuation
    private let sessionFile: URL

    init(generation: UInt64, sessionFile: URL) {
        self.generation = WorkerGeneration(rawValue: generation)
        self.sessionFile = sessionFile
        (events, stream) = AsyncStream.makeStream()
    }

    func send(_ command: PiRPCCommand, timeout: Duration?) async throws -> PiRPCResponse {
        switch command {
        case .getState:
            return PiRPCResponse(success: true, data: .object([
                "sessionId": .string("shared-session"),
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
            return PiRPCResponse(success: true, data: .object([
                "leafId": .string("e1"),
                "entries": .array([
                    .object([
                        "id": .string("e1"),
                        "type": .string("message"),
                        "message": .object(["role": .string("user"), "content": .string("Saved message")])
                    ])
                ])
            ]))
        default:
            return PiRPCResponse(success: true)
        }
    }

    func sendExtensionUIResponse(_ response: ExtensionUIResponse) {}

    func emit(_ inbound: PiRPCInboundRecord) {
        stream.yield(.inbound(inbound))
    }

    func shutdown() {
        stream.yield(.terminated(exitCode: 0, unexpected: false))
        stream.finish()
    }
}
