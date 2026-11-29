import AppKit

extension NativeCommandMenus {
    func makePiMenu() -> NSMenu {
        let menu = NSMenu(title: "Pi")
        add("Run Command…", to: menu) { $0.presentation = .commands }
        add("Account & Sign-In Status…", to: menu) { $0.presentation = .auth }
        addHandoff("Open in Terminal…", .open, to: menu)
        addSettings("Models & Behavior Settings…", tab: .defaults, to: menu)
        menu.addItem(.separator())
        addAdvancedCommands(to: submenu("Advanced", in: menu))
        return menu
    }

    private func addAdvancedCommands(to menu: NSMenu) {
        add("Reload Session…", to: menu, enabled: { $0.canRestartIdleWorker }) { [weak self] window in
            self?.performAsync(in: window) { await $0.restartIdleWorker() }
        }
        addForWorker("Keep Session Warm", to: menu, checked: { $0.keepLive }) { _, _, target in target.keepLive.toggle() }
        addForWorker("End Background Session…", to: menu) { [weak self] window, row, target in
            self?.performAsync(in: window, row: row) { await $0.endWorker(for: row, target: target) }
        }
        add("Replace Session…", to: menu, enabled: { $0.canModifyBinding }) { $0.replaceSession() }
        menu.addItem(.separator())
        addRetryCommands(to: submenu("Auto-Retry on Error", in: menu))
        let delivery = submenu("Queue Delivery Modes", in: menu)
        addQueueModes(to: submenu("Send Next Turn Delivery", in: delivery), steering: true)
        addQueueModes(to: submenu("Send After Turn Delivery", in: delivery), steering: false)
        let prefill = submenu("Suggested Draft", in: menu)
        add("Insert Suggested Draft", to: prefill, enabled: { $0.session.controls.pendingPrefill != nil }) {
            $0.session.acceptPrefill(true)
        }
        add("Dismiss Suggested Draft", to: prefill, enabled: { $0.session.controls.pendingPrefill != nil }) {
            $0.session.acceptPrefill(false)
        }
        add("Inspect Context Messages", to: menu, enabled: { $0.canInspectPi }) { $0.presentation = .messages }
        add("Diagnostics…", to: menu) { $0.presentation = .diagnostics }
        menu.addItem(.separator())
        addHistoryCommands(to: menu)
        menu.addItem(.separator())
        addTerminalCommands(to: menu)
        addSettings("Trust, Packages & Updates…", tab: .trust, to: menu)
    }

    private func addRetryCommands(to menu: NSMenu) {
        for enabled in [true, false] {
            add(enabled ? "Enable" : "Disable", to: menu, enabled: { $0.canInspectPi }, checked: { window in
                let application = window.application ?? RedEyeApplicationState.shared
                return application.autoRetryEnabled(for: window.session.state.generation) == enabled
            }) { $0.setAutoRetry(enabled) }
        }
    }

    private func addQueueModes(to menu: NSMenu, steering: Bool) {
        for mode in [QueueDeliveryMode.oneAtATime, .all] {
            add(QueueDeliveryOption.displayLabel(for: mode.rawValue), to: menu, enabled: { $0.canInspectPi }, checked: { window in
                let state = window.session.state
                return (steering ? state.steeringMode : state.followUpMode) == mode
            }) { window in
                window.runSessionAction { target in
                    if steering { try await target.setSteeringMode(mode) }
                    else { try await target.setFollowUpMode(mode) }
                }
            }
        }
    }

    private func addHistoryCommands(to menu: NSMenu) {
        add("New Temporary Conversation", to: menu) { $0.newTemporaryConversation() }
        add("Add History Folder…", to: menu) { $0.addHistoryFolder() }
        addForRow("Locate Missing Conversation…", to: menu, enabled: { $0.isMissingFile }) { $0.locateMissingPin($1) }
        addHandoff("Import Conversation in Terminal…", .importSession, to: menu)
        addHandoff("Share Conversation in Terminal…", .share, to: menu)
    }

    private func addTerminalCommands(to menu: NSMenu) {
        addHandoff("Provider Sign-In…", .login, to: menu)
        addHandoff("Provider Sign-Out…", .logout, to: menu)
        addHandoff("Manage MCP Servers in Terminal…", .mcpManager, to: menu)
        addHandoff("Manage Local Models in Terminal…", .llamaManager, to: menu)
        addHandoff("Pi Resource Configuration…", .configuration, to: menu)
        addHandoff("Reload Session in Terminal…", .reload, to: menu)
    }

    private func addHandoff(_ title: String, _ operation: TerminalHandoffOperation, to menu: NSMenu) {
        add(title, to: menu, enabled: { $0.selectedWorkspacePath != nil }) { $0.presentHandoff(operation) }
    }
}
