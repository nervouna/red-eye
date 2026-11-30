import Foundation
import Testing
@testable import RedEyeKit

@Suite("WindowLayout Tests")
struct WindowLayoutTests {
    @Test("Default startup layout is two-column with Inspector collapsed")
    @MainActor
    func defaultTwoColumnStartupLayout() {
        let layout = WindowLayoutPolicy.resolve(
            windowWidth: 1280,
            preferences: AppPreferences(),
            lastExplicitlyShownPanel: nil
        )
        #expect(layout.conversations == .inline)
        #expect(layout.sessionInfo == .collapsed)

        let state = WindowState(preferencesStore: nil, windowWidth: 1280, sessionRegistry: SessionRegistry())
        #expect(state.effectiveLayout.conversations == .inline)
        #expect(state.effectiveLayout.sessionInfo == .collapsed)
        #expect(state.presentedInspector == nil)
    }

    @Test("Header metrics preserve zero top offset and stable height while reserving leading clearance when sidebar collapses")
    func zeroJumpHeaderClearanceComputationWhenSidebarCollapses() {
        let inline = WindowLayoutPolicy.headerMetrics(conversations: .inline, hasNeedsInputBadge: false)
        let collapsed = WindowLayoutPolicy.headerMetrics(conversations: .collapsed, hasNeedsInputBadge: false)
        let collapsedWithBadge = WindowLayoutPolicy.headerMetrics(conversations: .collapsed, hasNeedsInputBadge: true)
        let overlay = WindowLayoutPolicy.headerMetrics(conversations: .overlay, hasNeedsInputBadge: false)

        #expect(inline.topOffset == 0)
        #expect(collapsed.topOffset == 0)
        #expect(collapsedWithBadge.topOffset == 0)
        #expect(overlay.topOffset == 0)

        #expect(inline.height == collapsed.height)
        #expect(inline.height == collapsedWithBadge.height)
        #expect(inline.height == overlay.height)
        #expect(inline.height == WindowLayoutPolicy.headerHeight)

        #expect(inline.leadingClearance == 0)
        #expect(collapsed.leadingClearance > WindowLayoutPolicy.trafficLightClearance)
        #expect(overlay.leadingClearance == collapsed.leadingClearance)
        #expect(
            collapsedWithBadge.leadingClearance
                == collapsed.leadingClearance + WindowLayoutPolicy.chromeControlSpacing + WindowLayoutPolicy.chromeControlWidth
        )
    }

    @Test("Persisted showSessionInfo true restores Inspector inline on window creation")
    @MainActor
    func restoresPersistedInspectorVisibilityWhenTrue() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyeRestoreTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = PreferencesStore(fileURL: tempDir.appendingPathComponent("preferences.json"))

        let firstWindow = WindowState(
            preferencesStore: store,
            windowWidth: 1280,
            sessionRegistry: SessionRegistry()
        )
        #expect(firstWindow.effectiveLayout.sessionInfo == .collapsed)

        firstWindow.toggleSessionInfo()
        #expect(firstWindow.preferences.showSessionInfo == true)
        #expect(firstWindow.effectiveLayout.sessionInfo == .inline)

        let restoredWindow = WindowState(
            preferencesStore: store,
            windowWidth: 1280,
            sessionRegistry: SessionRegistry()
        )
        #expect(restoredWindow.preferences.showSessionInfo == true)
        #expect(restoredWindow.effectiveLayout.conversations == .inline)
        #expect(restoredWindow.effectiveLayout.sessionInfo == .inline)
    }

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
        let prompt = "Saved message"
        let header = try JSONEncoder().encode(["type": "session", "id": "shared-session", "cwd": workspace.path])
        let message = try JSONSerialization.data(withJSONObject: [
            "type": "message",
            "message": ["role": "user", "content": prompt]
        ])
        try (header + Data("\n".utf8) + message + Data("\n".utf8)).write(to: sessionFile)
        let canonicalFile = SessionRegistry.canonicalSessionFileURL(sessionFile)
        let symlinkFile = root.appendingPathComponent("alias.jsonl")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: sessionFile)

        var launches = 0
        let worker = RegistryTestWorker(generation: 1, sessionFile: canonicalFile)
        let registry = SessionRegistry { _, _ in
            launches += 1
            return worker
        }

        let firstWindow = WindowState(
            preferencesStore: nil,
            windowWidth: 1280,
            sessionRegistry: registry,
            libraryEnvironment: ["PI_CODING_AGENT_SESSION_DIR": root.resolvingSymlinksInPath().path]
        )
        firstWindow.composerDidPresent()
        await firstWindow.discoverLibrary()
        let firstSession = firstWindow.openSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        defer { Task { await firstSession.shutdown() } }

        let deadline = ContinuousClock.now + .seconds(5)
        while firstSession.state.workerPhase != .ready {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }

        try #require(firstSession.controls.sessionName == nil)
        #expect(firstWindow.selectedConversationTitle == prompt)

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
        let deadline = ContinuousClock.now + .seconds(5)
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

    @MainActor
    @Test("Switching away in one window does not cancel shared preview load while another window displays it")
    func sharedPreviewLoadCancelledOnlyWhenLastWindowSwitchesAway() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyeSharedPreviewTests-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionFile = root.appendingPathComponent("saved.jsonl")
        let timestamp = "2026-01-01T00:00:00.000Z"
        let lines: [[String: Any]] = [
            ["type": "session", "version": 3, "id": "shared-preview", "timestamp": timestamp, "cwd": workspace.path],
            ["type": "message", "id": "m1", "parentId": NSNull(), "message": ["role": "user", "content": "Saved preview"]]
        ]
        var data = Data()
        for line in lines {
            data.append(try JSONSerialization.data(withJSONObject: line))
            data.append(10)
        }
        try data.write(to: sessionFile)

        actor Gate {
            private var started = false
            private var onStart: CheckedContinuation<Void, Never>?
            private var onRelease: CheckedContinuation<Void, Never>?

            func waitForRead() async {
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
        let registry = SessionRegistry()
        let savedHandle = SessionHandle()
        let savedCoordinator = registry.coordinator(for: savedHandle, workingDirectory: workspace)
        savedCoordinator.localHistoryReader = { url in
            await gate.waitForRead()
            return try await LocalSessionHistoryReader.read(from: url)
        }

        let firstWindow = WindowState(preferencesStore: nil, windowWidth: 1280, sessionRegistry: registry)
        let secondWindow = WindowState(preferencesStore: nil, windowWidth: 1280, sessionRegistry: registry)
        #expect(firstWindow.activeDraftHandle == savedHandle)
        #expect(secondWindow.activeDraftHandle == savedHandle)
        #expect(registry.displayedHandles == [savedHandle])

        savedCoordinator.previewSavedSession(sessionFile: sessionFile, workingDirectory: workspace)
        await gate.waitUntilStarted()
        #expect(savedCoordinator.state.isReconcilingHistory == true)

        firstWindow.newConversation()
        let otherHandle = firstWindow.activeDraftHandle
        #expect(otherHandle != savedHandle)
        #expect(secondWindow.activeDraftHandle == savedHandle)
        #expect(registry.displayedHandles == [savedHandle, otherHandle])
        #expect(savedCoordinator.state.isReconcilingHistory == true)

        secondWindow.selectDraft(otherHandle)
        #expect(registry.displayedHandles == [otherHandle])
        #expect(savedCoordinator.state.isReconcilingHistory == false)

        await gate.release()
        try await Task.sleep(for: .milliseconds(30))
        #expect(savedCoordinator.state.authoritativeRows.isEmpty)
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

    @MainActor
    @Test("An unbound draft leaves workspace selection to the empty canvas")
    func unboundDraftHasNoWorkspaceBanner() {
        let state = WindowState(preferencesStore: nil, sessionRegistry: SessionRegistry())
        #expect(state.selectedWorkspacePath == nil)
        #expect(state.canChooseWorkspace)
        #expect(!state.shouldShowWorkspaceBanner)
    }

    @Test("Workspace strip appears only for missing workspace, temporary, or starting states")
    func workspaceBannerVisibilityPredicate() {
        #expect(
            !WindowState.shouldShowWorkspaceBanner(
                canResume: false,
                hasMissingWorkspace: false,
                isTemporary: false,
                workerPhase: .ready
            )
        )
        #expect(
            !WindowState.shouldShowWorkspaceBanner(
                canResume: true,
                hasMissingWorkspace: false,
                isTemporary: false,
                workerPhase: .dormant
            )
        )
        #expect(
            WindowState.shouldShowWorkspaceBanner(
                canResume: false,
                hasMissingWorkspace: true,
                isTemporary: false,
                workerPhase: .dormant
            )
        )
        #expect(
            WindowState.shouldShowWorkspaceBanner(
                canResume: false,
                hasMissingWorkspace: false,
                isTemporary: true,
                workerPhase: .ready
            )
        )
        #expect(
            WindowState.shouldShowWorkspaceBanner(
                canResume: false,
                hasMissingWorkspace: false,
                isTemporary: false,
                workerPhase: .starting
            )
        )
    }

    @Test("SplitResizeDivider computes and clamps drag widths for conversations and sessionInfo")
    @MainActor
    func splitResizeDividerComputesAndClampsDragWidths() {
        #expect(
            SplitResizeDivider.targetWidth(
                for: .conversations,
                startWidth: 250,
                horizontalDelta: 35,
                windowWidth: 1280,
                oppositeInlineWidth: 290
            ) == 285
        )
        #expect(
            SplitResizeDivider.targetWidth(
                for: .conversations,
                startWidth: 250,
                horizontalDelta: -25,
                windowWidth: 1280,
                oppositeInlineWidth: 290
            ) == 225
        )
        #expect(
            SplitResizeDivider.targetWidth(
                for: .conversations,
                startWidth: 250,
                horizontalDelta: -500,
                windowWidth: 1280,
                oppositeInlineWidth: 290
            ) == AppPreferences.conversationsWidthRange.lowerBound
        )
        #expect(
            SplitResizeDivider.targetWidth(
                for: .conversations,
                startWidth: 250,
                horizontalDelta: 500,
                windowWidth: 1280,
                oppositeInlineWidth: 290
            ) == AppPreferences.conversationsWidthRange.upperBound
        )
        #expect(
            SplitResizeDivider.targetWidth(
                for: .conversations,
                startWidth: 250,
                horizontalDelta: .nan,
                windowWidth: 1280
            ) == 250
        )

        #expect(
            SplitResizeDivider.targetWidth(
                for: .sessionInfo,
                startWidth: 290,
                horizontalDelta: -45,
                windowWidth: 1280,
                oppositeInlineWidth: 250
            ) == 335
        )
        #expect(
            SplitResizeDivider.targetWidth(
                for: .sessionInfo,
                startWidth: 290,
                horizontalDelta: 30,
                windowWidth: 1280,
                oppositeInlineWidth: 250
            ) == 260
        )
        #expect(
            SplitResizeDivider.targetWidth(
                for: .sessionInfo,
                startWidth: 290,
                horizontalDelta: 500,
                windowWidth: 1280,
                oppositeInlineWidth: 250
            ) == AppPreferences.sessionInfoWidthRange.lowerBound
        )
        #expect(
            SplitResizeDivider.targetWidth(
                for: .sessionInfo,
                startWidth: 290,
                horizontalDelta: -500,
                windowWidth: 1280,
                oppositeInlineWidth: 250
            ) == AppPreferences.sessionInfoWidthRange.upperBound
        )
        #expect(
            SplitResizeDivider.targetWidth(
                for: .sessionInfo,
                startWidth: 290,
                horizontalDelta: .infinity,
                windowWidth: 1280
            ) == 290
        )
        #expect(
            SplitResizeDivider.targetWidth(
                for: .conversations,
                startWidth: 250,
                horizontalDelta: 500,
                windowWidth: .infinity
            ) == AppPreferences.conversationsWidthRange.upperBound
        )
        #expect(
            SplitResizeDivider.targetWidth(
                for: .sessionInfo,
                startWidth: 290,
                horizontalDelta: -500,
                windowWidth: 1050,
                oppositeInlineWidth: .nan
            ) == AppPreferences.sessionInfoWidthRange.upperBound
        )
    }

    @Test("SplitResizeDivider clamps single-inline 800pt window drag so Conversations stays inline")
    @MainActor
    func splitResizeDividerClampsSingleInlineWidthIn800ptWindow() {
        let target = SplitResizeDivider.targetWidth(
            for: .conversations,
            startWidth: 250,
            horizontalDelta: 500,
            windowWidth: 800,
            oppositeInlineWidth: 0
        )
        #expect(target == 319)

        let layout = WindowLayoutPolicy.resolve(
            windowWidth: 800,
            preferences: AppPreferences(
                showConversations: true,
                conversationsWidth: target,
                showSessionInfo: false
            ),
            lastExplicitlyShownPanel: nil
        )
        #expect(layout.conversations == .inline)
        #expect(layout.conversationsWidth == 319)
        #expect(layout.sessionInfo == .collapsed)
    }

    @Test("SplitResizeDivider clamps dual-inline 1050pt window drags so neither panel collapses")
    @MainActor
    func splitResizeDividerClampsDualInlineWidthsIn1050ptWindow() {
        let conversationsTarget = SplitResizeDivider.targetWidth(
            for: .conversations,
            startWidth: 250,
            horizontalDelta: 500,
            windowWidth: 1050,
            oppositeInlineWidth: 290
        )
        #expect(conversationsTarget == 278)

        let afterConversationsDrag = WindowLayoutPolicy.resolve(
            windowWidth: 1050,
            preferences: AppPreferences(
                showConversations: true,
                conversationsWidth: conversationsTarget,
                showSessionInfo: true,
                sessionInfoWidth: 290
            ),
            lastExplicitlyShownPanel: nil
        )
        #expect(afterConversationsDrag.conversations == .inline)
        #expect(afterConversationsDrag.sessionInfo == .inline)
        #expect(afterConversationsDrag.conversationsWidth == 278)

        let sessionInfoTarget = SplitResizeDivider.targetWidth(
            for: .sessionInfo,
            startWidth: 290,
            horizontalDelta: -500,
            windowWidth: 1050,
            oppositeInlineWidth: 250
        )
        #expect(sessionInfoTarget == 318)

        let afterSessionInfoDrag = WindowLayoutPolicy.resolve(
            windowWidth: 1050,
            preferences: AppPreferences(
                showConversations: true,
                conversationsWidth: 250,
                showSessionInfo: true,
                sessionInfoWidth: sessionInfoTarget
            ),
            lastExplicitlyShownPanel: nil
        )
        #expect(afterSessionInfoDrag.conversations == .inline)
        #expect(afterSessionInfoDrag.sessionInfo == .inline)
        #expect(afterSessionInfoDrag.sessionInfoWidth == 318)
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
