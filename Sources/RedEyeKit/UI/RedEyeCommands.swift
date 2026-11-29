import AppKit
import SwiftUI

public struct RedEyeCommands: Commands {
    public static let mainWindowID = "main"
    public static let shortcutsWindowID = "keyboard-shortcuts"

    @FocusedValue(\.windowState) private var windowState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .appTermination) {
            Button("Quit Red Eye") { Self.requestQuit() }.keyboardShortcut("q")
        }
        CommandGroup(replacing: .newItem) { fileMenu }
        CommandGroup(replacing: .saveItem) {
            Button("Close Window") { NSApplication.shared.keyWindow?.performClose(nil) }.keyboardShortcut("w")
                .disabled(NSApplication.shared.keyWindow == nil)
        }
        CommandGroup(after: .textEditing) { editMenu }
        CommandGroup(after: .sidebar) { viewMenu }
        CommandMenu("Conversation") { conversationMenu }
        CommandMenu("Workspace") { workspaceMenu }
        CommandMenu("Pi") { piMenu }
        CommandGroup(replacing: .help) { helpMenu }
    }

    private var fileMenu: some View {
        Group {
            Button("New Conversation") {
                if let windowState { windowState.newConversation() }
                else { openWindow(id: Self.mainWindowID) }
            }
            .keyboardShortcut("n")
            item("New Temporary Conversation") { $0.newTemporaryConversation() }
            Button("New Window") { openWindow(id: Self.mainWindowID) }.keyboardShortcut("n", modifiers: [.shift, .command])
            Divider()
            item("Open Session File…") { window in Task { await window.openConversation() } }.keyboardShortcut("o")
            item("Continue Latest") { window in Task { await window.continueLatest() } }
            item("Add History Folder…") { $0.addHistoryFolder() }
            item("Locate Missing Session…", enabled: windowState?.menuLibraryRow?.isMissingFile == true) { window in
                if let row = window.menuLibraryRow { window.locateMissingPin(row) }
            }
            item("Reveal Session File", enabled: windowState?.menuLibraryRow?.sessionFile != nil) { window in
                if let row = window.menuLibraryRow { window.revealLibraryFile(row) }
            }
            Divider()
            item("Export HTML…", enabled: ready) { window in Task { await window.exportHTML() } }
            item("Export Active Branch JSONL…", enabled: idle && windowState?.session.controls.sessionFile != nil) { window in
                Task { await window.exportActiveBranch() }
            }
            handoff("Import in Pi Terminal…", .importSession)
            handoff("Share in Pi Terminal…", .share)
        }
    }

    private var editMenu: some View {
        Group {
            Divider()
            item("Find in Conversation") { $0.findInConversation() }.keyboardShortcut("f")
            item("Find Next", enabled: hasTranscriptQuery) { $0.transcriptNavigation = TranscriptNavigation(destination: .nextMatch) }
                .keyboardShortcut("g")
            item("Find Previous", enabled: hasTranscriptQuery) { $0.transcriptNavigation = TranscriptNavigation(destination: .previousMatch) }
                .keyboardShortcut("g", modifiers: [.shift, .command])
            item("Search Conversations") { $0.searchConversations() }.keyboardShortcut("f", modifiers: [.shift, .command])
            item("Copy Selected Message", enabled: windowState?.selectedTranscriptRow != nil) {
                if let row = $0.selectedTranscriptRow { copyToPasteboard(row.copyableText) }
            }
            item("Copy Last Reply", enabled: ready || windowState?.session.transcript.authoritativeRows.isEmpty == false) { window in
                Task { await window.copyLastReply() }
            }
            item("Attach File…") { $0.attachFilesFromMenu() }
            item("Insert Path…") { $0.insertPathRequest += 1 }
            item("Paste Image") { _ = $0.pasteComposerImage() }
            item("Edit Draft in External Editor…") { $0.presentation = .draftEditor }
            Menu("Draft Prefill") {
                item("Insert Prefill", enabled: hasPrefill) { $0.session.acceptPrefill(true) }
                item("Dismiss Prefill", enabled: hasPrefill) { $0.session.acceptPrefill(false) }
            }
            Menu("Remove Attachment") {
                if let window = windowState {
                    let target = window.session
                    ForEach(target.attachments) { attachment in
                        Button(attachment.displayName) { target.removeAttachment(attachment.id) }
                    }
                }
            }
            .disabled(windowState?.session.attachments.isEmpty != false)
        }
    }

    private var viewMenu: some View {
        Group {
            item("Show/Hide Conversations") { $0.toggleConversations() }
                .keyboardShortcut("s", modifiers: [.control, .command])
            item("Show/Hide Session Info") { $0.toggleSessionInfo() }
                .keyboardShortcut("0", modifiers: [.option, .command])
            item("Show Context Details") { $0.revealInspector(.context) }
            item("Focus Composer") { $0.focusComposer() }
            Menu("Library") { libraryMenu }
            Menu("Transcript") {
                item("Jump to Latest") { $0.transcriptNavigation = TranscriptNavigation(destination: .latest) }
                item("Previous Prompt") { $0.transcriptNavigation = TranscriptNavigation(destination: .previousPrompt) }
                item("Next Prompt") { $0.transcriptNavigation = TranscriptNavigation(destination: .nextPrompt) }
                toggle("Show Thinking", value: { $0.showThinking }, set: { $0.showThinking = $1 })
                item("Expand Tool Results") { $0.setAllToolResultsExpanded(true) }
                item("Collapse Tool Results") { $0.setAllToolResultsExpanded(false) }
                item("Inspect Selected Output…", enabled: windowState?.selectedTranscriptRow != nil) { $0.presentation = .transcriptOutput }
            }
        }
    }

    private var libraryMenu: some View {
        Group {
            ForEach(ConversationGroupingMode.allCases) { mode in
                toggle("Group by \(mode.displayName)", value: { $0.preferences.groupingMode == mode }, set: { window, _ in
                    window.setGroupingMode(mode)
                })
            }
            Divider()
            toggle("Named Only", value: { $0.libraryNamedOnly }, set: { $0.libraryNamedOnly = $1 })
            toggle("Current Directory", value: { $0.libraryCurrentDirectoryOnly }, set: { $0.libraryCurrentDirectoryOnly = $1 })
            toggle("Show Missing Workspaces", value: { $0.libraryShowMissingWorkspaces }, set: { $0.libraryShowMissingWorkspaces = $1 })
            Menu("Sort Order") {
                ForEach(LibrarySortOrder.allCases, id: \.self) { sort in
                    toggle(sort.rawValue.capitalized, value: { $0.librarySortOrder == sort }, set: { window, _ in
                        window.librarySortOrder = sort
                    })
                }
            }
            item("Search File Contents", enabled: windowState?.conversationsSearchQuery.isEmpty == false) { window in
                window.searchConversations()
                window.contentSearchRequest += 1
            }
            item("Expand Sections") { $0.collapsedLibrarySections.removeAll() }
            item("Collapse Sections") { window in window.collapsedLibrarySections = Set(window.librarySections.map(\.id)) }
            item("Refresh History") { window in
                if window.effectiveLayout.conversations == .collapsed { window.toggleConversations() }
                window.refreshLibrary()
            }
        }
    }

    private var conversationMenu: some View {
        Group {
            item("Resume Conversation", enabled: windowState?.canResumeFromMenu == true) { window in
                if let row = window.menuLibraryRow, !window.isSelected(row) {
                    Task { await window.activateLibraryRow(row) }
                } else { window.resumeDisplayedConversation() }
            }
            item("Rename…", enabled: windowState?.menuLibraryRow.map { $0.sessionFile != nil || $0.hasActiveWorker } == true) { window in
                Task { await window.renameMenuConversation() }
            }
            item(windowState?.menuLibraryRow?.isPinned == true ? "Unpin" : "Pin", enabled: windowState?.menuLibraryRow != nil) { window in
                if let row = window.menuLibraryRow { window.togglePin(row) }
            }
            item("Move to Trash…", enabled: windowState?.menuLibraryRow?.hasActiveWorker == false && windowState?.menuLibraryRow?.sessionFile != nil) {
                $0.trashMenuConversation()
            }
            toggle("Keep Worker Live", enabled: menuTarget?.ownsWorker == true, value: { window in
                window.menuLibraryRow.flatMap { window.libraryCoordinator($0) }?.keepLive == true
            }, set: { window, enabled in
                if let row = window.menuLibraryRow { window.libraryCoordinator(row)?.keepLive = enabled }
            })
            item("End Worker…", enabled: menuTarget?.ownsWorker == true) { window in Task { await window.endWorker() } }
            item("Replace Session in This Worker…", enabled: idle) { $0.replaceSession() }
            Divider()
            Menu("Send & Queue") { sendMenu }
            item("Stop Run", enabled: windowState?.session.canStopRun == true) { $0.session.stopRun() }
            item("Cancel Retry", enabled: retrying) { $0.runSessionAction { try await $0.abortRetry() } }
            Menu("Auto-Retry") {
                item("Enable", enabled: ready) { $0.runSessionAction { try await $0.setAutoRetry(true) } }
                item("Disable", enabled: ready) { $0.runSessionAction { try await $0.setAutoRetry(false) } }
            }
            Menu("Requests") { requestsMenu }
            Menu("Model & Context") { modelMenu }
            Menu("History") { historyMenu }
        }
    }

    private var sendMenu: some View {
        Group {
            item("Send", enabled: canSend && !activeRun) { $0.submitDraft() }
            item("Queue after Run", enabled: canSend && activeRun) { $0.submitDraft() }
            item("Steer Next Turn", enabled: canSend && activeRun) { $0.routeComposerSubmission(steering: true) }
            Menu("Steering Delivery") { queueModes(steering: true) }
            Menu("Follow-up Delivery") { queueModes(steering: false) }
            item("Retrieve Queued Text", enabled: ready) { window in
                window.runSessionAction { _ = try await $0.retrieveQueuedText() }
            }
            item("Run Shell Command…", enabled: ready && !activeRun) { $0.presentation = .shell }
            item("Stop Shell Command", enabled: windowState?.session.controls.directShellCommandId != nil) { $0.session.stopDirectShell() }
        }
    }

    private func queueModes(steering: Bool) -> some View {
        ForEach([QueueDeliveryMode.oneAtATime, .all], id: \.self) { mode in
            toggle(mode == .all ? "All" : "One at a Time", enabled: ready, value: { window in
                let state = window.session.state
                return (steering ? state.steeringMode : state.followUpMode) == mode
            }, set: { window, _ in
                window.runSessionAction { target in
                    if steering { try await target.setSteeringMode(mode) }
                    else { try await target.setFollowUpMode(mode) }
                }
            })
        }
    }

    private var requestsMenu: some View {
        Group {
            item("Go to Next Needing Input", enabled: (windowState?.backgroundNeedsInput.count ?? 0) > 0) { $0.jumpToNeedsInput() }
            item("Focus Current Request", enabled: hasRequest) { $0.requestFocusRevision += 1 }
            item("Cancel Current Request", enabled: hasRequest) { window in
                if let dialog = window.session.controls.blockingDialogs.first { window.session.cancelDialog(dialog.id) }
            }
        }
    }

    private var modelMenu: some View {
        Group {
            item("Choose Model…", enabled: ready) { $0.composerPicker = .model }
            item("Cycle Model", enabled: ready) { $0.runSessionAction { _ = try await $0.cycleModel() } }
            item("Choose Thinking Level…", enabled: ready) { $0.composerPicker = .thinking }
            item("Cycle Thinking", enabled: ready) { $0.runSessionAction { _ = try await $0.cycleThinkingLevel() } }
            Button("Manage Defaults & Scoped Models…") { showSettings(.defaults) }
            Divider()
            item("Refresh Context", enabled: windowState?.session.canRefreshContext == true) { $0.refreshContext() }
            item("Compact with Instructions…", enabled: idle) { $0.presentation = .compact }
            toggle("Auto-Compaction", enabled: ready, value: { $0.session.state.autoCompactionEnabled }, set: { $0.setAutoCompaction($1) })
            item("Inspect Current Messages", enabled: ready) { $0.presentation = .messages }
            item("Show Usage") { $0.revealInspector(.usage) }
        }
    }

    private var historyMenu: some View {
        Group {
            item("Browse Session Tree…", enabled: ready) { $0.browseTree() }
            item("Fork from Message…", enabled: idle) { $0.presentation = .fork }
            item("Clone Current Branch", enabled: idle) { $0.runSessionAction { try await $0.cloneCurrentBranch() } }
            item("Open Parent Conversation", enabled: windowState?.session.controls.sessionFile != nil) { window in
                Task { await window.openParentConversation() }
            }
            item("Fork in Another Directory…", enabled: windowState?.session.controls.sessionFile != nil) { window in
                if let file = window.session.controls.sessionFile { window.forkInAnotherDirectory(file: file) }
            }
        }
    }

    private var workspaceMenu: some View {
        Group {
            item("Choose Workspace…", enabled: windowState?.canChooseWorkspace == true) { $0.chooseWorkspace() }
            item("Locate Missing Workspace…", enabled: hasWorkspace && windowState?.workspaceExists == false && windowState?.session.controls.sessionFile != nil) {
                if let file = $0.session.controls.sessionFile { $0.forkInAnotherDirectory(file: file, locating: true) }
            }
            item("Copy Path", enabled: hasWorkspace) {
                if let path = $0.selectedWorkspacePath { copyToPasteboard(path) }
            }
            item("Reveal in Finder", enabled: windowState?.workspaceExists == true) {
                if let directory = $0.session.controls.workingDirectory { NSWorkspace.shared.activateFileViewerSelecting([directory]) }
            }
            item("Open Repository in Browser", enabled: windowState?.presentedInspector?.repository != nil) { $0.openRepository() }
            Menu("Git Commits") {
                item("Show Recent Commits") { $0.revealInspector(.git) }
                item("Refresh Git Commits", enabled: canInspectWorkspace) { $0.refreshGitFromMenu() }
                item("Load More", enabled: windowState?.presentedInspector?.canLoadMore == true) { $0.refreshGitFromMenu(more: true) }
                item("Copy Selected SHA", enabled: windowState?.presentedInspector?.selectedCommit != nil) {
                    if let commit = $0.presentedInspector?.selectedCommit { copyToPasteboard(commit.sha) }
                }
                item("Open Selected Commit", enabled: windowState?.presentedInspector?.selectedCommit?.commitURL != nil) {
                    if let url = $0.presentedInspector?.selectedCommit?.commitURL { openSafeHTTPS(url) }
                }
            }
            Menu("Pull Requests") {
                item("Show Pull Requests") { $0.revealInspector(.pullRequests) }
                item("Look Up Pull Requests", enabled: canInspectWorkspace) { $0.lookupPullRequestsFromMenu() }
                item("Open Selected Pull Request", enabled: windowState?.presentedInspector?.selectedPR?.url?.scheme == "https") {
                    if let url = $0.presentedInspector?.selectedPR?.url { openSafeHTTPS(url) }
                }
            }
        }
    }

    private var piMenu: some View {
        Group {
            item("Run Command…") { $0.presentation = .commands }
            item("Check Auth Status (No Secrets)") { $0.presentation = .auth }
            Button("Open Configuration…") { showSettings(.defaults) }
            handoff("Open in Pi Terminal…", .open)
            item("Restart Idle Worker…", enabled: windowState?.canRestartIdleWorker == true) { window in Task { await window.restartIdleWorker() } }
            Menu("Administration") {
                handoff("Provider Sign-in…", .login)
                handoff("Provider Sign-out…", .logout)
                handoff("MCP Manager…", .mcpManager)
                handoff("Local Model Manager…", .llamaManager)
                handoff("Pi Resource Configuration…", .configuration)
                Button("Trust, Packages & Updates…") { showSettings(.trust) }
                handoff("Reload in Pi Terminal…", .reload)
            }
        }
    }

    private var helpMenu: some View {
        Group {
            Button("Keyboard Shortcuts…") { openWindow(id: Self.shortcutsWindowID) }
            Button("Pi Help") {
                if let url = URL(string: "https://github.com/earendil-works/pi") { openSafeHTTPS(url) }
            }
            item("Installed Release Notes") { window in Task { await window.showReleaseNotes() } }
            item("Diagnostics…") { $0.presentation = .diagnostics }
            item("Report a Bug…") { window in
                let directory = window.session.controls.workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser
                window.presentHandoff(.bug, directory: directory)
            }
        }
    }

    private var ready: Bool { windowState?.canInspectPi == true }
    private var idle: Bool { windowState?.canModifyBinding == true }
    private var activeRun: Bool { windowState?.session.isRunActive == true }
    private var canSend: Bool { windowState?.canSendComposer == true }
    private var canInspectWorkspace: Bool { windowState?.inspectorContext != nil }
    private var hasWorkspace: Bool { windowState?.selectedWorkspacePath != nil }
    private var hasTranscriptQuery: Bool { windowState?.transcriptSearchQuery.isEmpty == false }
    private var hasPrefill: Bool { windowState?.session.controls.pendingPrefill != nil }
    private var hasRequest: Bool { windowState?.session.controls.blockingDialogs.isEmpty == false }
    private var menuTarget: SessionCoordinator? { windowState?.menuLibraryRow.flatMap { windowState?.libraryCoordinator($0) } }
    private var retrying: Bool {
        if case .retrying = windowState?.session.controls.runPhase { return true }
        return false
    }

    private func item(_ title: String, enabled: Bool = true, action: @escaping (WindowState) -> Void) -> some View {
        Button(title) { if let windowState { action(windowState) } }.disabled(!enabled || windowState == nil)
    }

    private func toggle(_ title: String, enabled: Bool = true, value: @escaping (WindowState) -> Bool,
                        set: @escaping (WindowState, Bool) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { windowState.map(value) ?? false }, set: { enabled in
            if let windowState { set(windowState, enabled) }
        }))
        .disabled(!enabled || windowState == nil)
    }

    private func handoff(_ title: String, _ operation: TerminalHandoffOperation) -> some View {
        item(title, enabled: hasWorkspace) { $0.presentHandoff(operation) }
    }

    private func showSettings(_ tab: SettingsTab) {
        RedEyeApplicationState.shared.settingsTab = tab
        openSettings()
    }

    @MainActor static func requestQuit() { NSApplication.shared.terminate(nil) }
}
