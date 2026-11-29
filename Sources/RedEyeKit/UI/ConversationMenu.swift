import SwiftUI

struct ConversationMenu: View {
    let window: WindowState?
    let showSettings: (SettingsTab) -> Void

    var body: some View {
        MenuButtons(Self.libraryActions) { [weak window] in window.map(LibrarySelection.init) }
        Divider()
        MenuButtons(Self.runActions, window: window)
        Divider()
        Menu("Send & Queue") {
            MenuButtons(Self.sendActions, window: window)
            Divider()
            MenuButtons(Self.shellActions, window: window)
        }
        Menu("Requests") { MenuButtons(Self.requestActions, window: window) }
        Menu("Model & Context") {
            MenuButtons(Self.modelActions, window: window)
            Button("Manage Defaults & Scoped Models…") { showSettings(.defaults) }
            Divider()
            MenuButtons(Self.contextActions, window: window)
            Toggle("Auto-Summarize Context", isOn: Binding(get: { [weak window] in
                window?.session.state.autoCompactionEnabled == true
            }, set: { [weak window] enabled in
                guard let window, window.canInspectPi else { return }
                window.setAutoCompaction(enabled)
            }))
            .disabled(window?.canInspectPi != true)
            Button("Show Context & Usage") { [weak window] in window?.revealInspector(.context) }
                .disabled(window == nil)
        }
        Menu("Branches & Forking") { MenuButtons(Self.branchActions, window: window) }
    }

    private struct LibrarySelection {
        let window: WindowState
        let row: LibraryConversationRow?

        @MainActor init(window: WindowState) {
            self.window = window
            row = window.menuLibraryRow
        }
    }

    private static let libraryActions: [MenuButton<LibrarySelection>] = [
        MenuButton("Resume Conversation", enabled: { selection in
            if let row = selection.row, !selection.window.isSelected(row) { return !row.isMissingFile }
            return selection.window.canResume
        }) { selection in
            let window = selection.window
            if let row = selection.row, !window.isSelected(row) {
                Task { await window.activateLibraryRow(row) }
            } else {
                window.resumeDisplayedConversation()
            }
        },
        MenuButton("Rename…", enabled: { $0.row.map { $0.sessionFile != nil || $0.hasActiveWorker } == true }) { selection in
            if let row = selection.row { Task { await selection.window.renameMenuConversation(row) } }
        },
        MenuButton("Pin", alternateTitle: { $0.row?.isPinned == true ? "Unpin" : nil }, enabled: { $0.row != nil }) { selection in
            if let row = selection.row { selection.window.togglePin(row) }
        },
        MenuButton("Move to Trash…", enabled: { $0.row?.hasActiveWorker == false && $0.row?.sessionFile != nil }) { selection in
            if let row = selection.row { selection.window.trashMenuConversation(row) }
        }
    ]

    private static let runActions: [MenuButton<WindowState>] = [
        MenuButton("Stop", enabled: { $0.session.canStopRun }) { $0.session.stopRun() },
        MenuButton("Cancel Retry", enabled: { window in
            if case .retrying = window.session.controls.runPhase { return true }
            return false
        }) { $0.runSessionAction { try await $0.abortRetry() } }
    ]

    private static let sendActions: [MenuButton<WindowState>] = [
        MenuButton("Send", enabled: { $0.canSendComposer && !$0.session.isRunActive }) { $0.submitDraft() },
        MenuButton("Send After Current Turn", enabled: { $0.canSendComposer && $0.session.isRunActive }) { $0.submitDraft() },
        MenuButton("Send Next Turn", enabled: { $0.canSendComposer && $0.session.isRunActive }) {
            $0.routeComposerSubmission(steering: true)
        },
        MenuButton("Retrieve Queued Messages", enabled: { $0.canInspectPi }) { window in
            window.runSessionAction { _ = try await $0.retrieveQueuedText() }
        }
    ]

    private static let shellActions: [MenuButton<WindowState>] = [
        MenuButton("Run Shell Command…", enabled: { $0.canInspectPi && !$0.session.isRunActive }) { $0.presentation = .shell },
        MenuButton("Stop Shell Command", enabled: { $0.session.controls.directShellCommandId != nil }) { $0.session.stopDirectShell() }
    ]

    private static let requestActions: [MenuButton<WindowState>] = [
        MenuButton("Go to Next Needing Input", enabled: { $0.backgroundNeedsInput.count > 0 }) { $0.jumpToNeedsInput() },
        MenuButton("Focus Current Request", enabled: hasRequest) { $0.requestFocusRevision += 1 },
        MenuButton("Cancel Current Request", enabled: hasRequest) { window in
            if let dialog = window.session.controls.blockingDialogs.first { window.session.cancelDialog(dialog.id) }
        }
    ]

    private static func hasRequest(_ window: WindowState) -> Bool { !window.session.controls.blockingDialogs.isEmpty }

    private static let modelActions: [MenuButton<WindowState>] = [
        MenuButton("Choose Model…", enabled: { $0.canInspectPi }) { $0.composerPicker = .model },
        MenuButton("Cycle Model", enabled: { $0.canInspectPi }) { $0.runSessionAction { _ = try await $0.cycleModel() } },
        MenuButton("Choose Thinking Level…", enabled: { $0.canInspectPi }) { $0.composerPicker = .thinking },
        MenuButton("Cycle Thinking Level", enabled: { $0.canInspectPi }) { $0.runSessionAction { _ = try await $0.cycleThinkingLevel() } }
    ]

    private static let contextActions: [MenuButton<WindowState>] = [
        MenuButton("Refresh Context", enabled: { $0.session.canRefreshContext }) { $0.refreshContext() },
        MenuButton("Summarize Context…", enabled: { $0.canModifyBinding }) { $0.presentation = .compact }
    ]

    private static let branchActions: [MenuButton<WindowState>] = [
        MenuButton("Fork from Message…", enabled: { $0.canModifyBinding }) { $0.presentation = .fork },
        MenuButton("Browse Branches…", enabled: { $0.canInspectPi }) { $0.browseTree() },
        MenuButton("Clone Current Branch", enabled: { $0.canModifyBinding }) { $0.runSessionAction { try await $0.cloneCurrentBranch() } },
        MenuButton("Open Parent Conversation", enabled: { $0.session.controls.sessionFile != nil }) { window in
            Task { await window.openParentConversation() }
        },
        MenuButton("Fork in Another Folder…", enabled: { $0.session.controls.sessionFile != nil }) { window in
            if let file = window.session.controls.sessionFile { window.forkInAnotherDirectory(file: file) }
        }
    ]
}
