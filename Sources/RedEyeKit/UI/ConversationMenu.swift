import AppKit

extension NativeCommandMenus {
    func makeConversationMenu() -> NSMenu {
        let menu = NSMenu(title: "Conversation")
        addLibraryCommands(to: menu)
        menu.addItem(.separator())
        add("Stop", to: menu, enabled: { $0.session.canStopRun }) { $0.session.stopRun() }
        add("Cancel Retry", to: menu, enabled: { window in
            if case .retrying = window.session.controls.runPhase { return true }
            return false
        }) { $0.runSessionAction { try await $0.abortRetry() } }
        menu.addItem(.separator())
        addSendCommands(to: submenu("Send & Queue", in: menu))
        addRequestCommands(to: submenu("Requests", in: menu))
        addModelCommands(to: submenu("Model & Context", in: menu))
        addBranchCommands(to: submenu("Branches & Forking", in: menu))
        return menu
    }

    private func addLibraryCommands(to menu: NSMenu) {
        add("Resume Conversation", to: menu, enabled: { $0.canResumeFromMenu }) { [weak self] window in
            if let row = window.menuLibraryRow, !window.isSelected(row) {
                self?.performAsync(in: window, row: row) { await $0.activateLibraryRow(row) }
            } else {
                window.resumeDisplayedConversation()
            }
        }
        addForRow("Rename…", to: menu, enabled: { $0.sessionFile != nil || $0.hasActiveWorker }) { [weak self] window, row in
            self?.performAsync(in: window, row: row) { await $0.renameMenuConversation(row) }
        }
        addForRow("Pin", to: menu, alternateTitle: { $0.isPinned ? "Unpin" : nil }) { $0.togglePin($1) }
        addForRow("Move to Trash…", to: menu, enabled: { !$0.hasActiveWorker && $0.sessionFile != nil }) {
            $0.trashMenuConversation($1)
        }
    }

    private func addSendCommands(to menu: NSMenu) {
        add("Send", to: menu, enabled: { $0.canSendComposer && !$0.session.isRunActive }) { $0.submitDraft() }
        add("Send After Current Turn", to: menu, enabled: { $0.canSendComposer && $0.session.isRunActive }) { $0.submitDraft() }
        add("Send Next Turn", to: menu, enabled: { $0.canSendComposer && $0.session.isRunActive }) {
            $0.routeComposerSubmission(steering: true)
        }
        add("Retrieve Queued Messages", to: menu, enabled: { $0.canInspectPi }) { window in
            window.runSessionAction { _ = try await $0.retrieveQueuedText() }
        }
        menu.addItem(.separator())
        add("Run Shell Command…", to: menu, enabled: { $0.canInspectPi && !$0.session.isRunActive }) { $0.presentation = .shell }
        add("Stop Shell Command", to: menu, enabled: { $0.session.controls.directShellCommandId != nil }) {
            $0.session.stopDirectShell()
        }
    }

    private func addRequestCommands(to menu: NSMenu) {
        add("Go to Next Needing Input", to: menu, enabled: { $0.backgroundNeedsInput.count > 0 }) { $0.jumpToNeedsInput() }
        add("Focus Current Request", to: menu, enabled: { !$0.session.controls.blockingDialogs.isEmpty }) {
            $0.requestFocusRevision += 1
        }
        add("Cancel Current Request", to: menu, enabled: { !$0.session.controls.blockingDialogs.isEmpty }) { window in
            if let dialog = window.session.controls.blockingDialogs.first { window.session.cancelDialog(dialog.id) }
        }
    }

    private func addModelCommands(to menu: NSMenu) {
        add("Choose Model…", to: menu, enabled: { $0.canInspectPi }) { $0.composerPicker = .model }
        add("Cycle Model", to: menu, enabled: { $0.canInspectPi }) { $0.runSessionAction { _ = try await $0.cycleModel() } }
        add("Choose Thinking Level…", to: menu, enabled: { $0.canInspectPi }) { $0.composerPicker = .thinking }
        add("Cycle Thinking Level", to: menu, enabled: { $0.canInspectPi }) {
            $0.runSessionAction { _ = try await $0.cycleThinkingLevel() }
        }
        addSettings("Manage Defaults & Scoped Models…", tab: .defaults, to: menu)
        menu.addItem(.separator())
        add("Refresh Context", to: menu, enabled: { $0.session.canRefreshContext }) { $0.refreshContext() }
        add("Summarize Context…", to: menu, enabled: { $0.canModifyBinding }) { $0.presentation = .compact }
        add("Auto-Summarize Context", to: menu, enabled: { $0.canInspectPi }, checked: { $0.session.state.autoCompactionEnabled == true }) {
            $0.setAutoCompaction($0.session.state.autoCompactionEnabled != true)
        }
        add("Show Context & Usage", to: menu) { $0.revealInspector(.context) }
    }

    private func addBranchCommands(to menu: NSMenu) {
        add("Fork from Message…", to: menu, enabled: { $0.canModifyBinding }) { $0.presentation = .fork }
        add("Browse Branches…", to: menu, enabled: { $0.canInspectPi }) { $0.browseTree() }
        add("Clone Current Branch", to: menu, enabled: { $0.canModifyBinding }) {
            $0.runSessionAction { try await $0.cloneCurrentBranch() }
        }
        add("Open Parent Conversation", to: menu, enabled: { $0.session.controls.sessionFile != nil }) { [weak self] window in
            self?.performAsync(in: window) { await $0.openParentConversation() }
        }
        add("Fork in Another Folder…", to: menu, enabled: { $0.session.controls.sessionFile != nil }) { window in
            if let file = window.session.controls.sessionFile { window.forkInAnotherDirectory(file: file) }
        }
    }
}
