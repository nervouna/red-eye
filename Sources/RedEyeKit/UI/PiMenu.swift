import SwiftUI

struct PiMenu: View {
    let window: WindowState?
    let showSettings: (SettingsTab) -> Void

    var body: some View {
        MenuButtons(Self.primaryActions, window: window)
        Button("Models & Behavior Settings…") { showSettings(.defaults) }
        Divider()
        Menu("Advanced") { advanced }
    }

    private var advanced: some View {
        Group {
            Button("Reload Session…") { [weak window] in
                if let window { Task { await window.restartIdleWorker() } }
            }
            .disabled(window?.canRestartIdleWorker != true)
            workerActions
            Button("Replace Session…") { [weak window] in window?.replaceSession() }
                .disabled(window?.canModifyBinding != true)
            Divider()
            Menu("Auto-Retry on Error") {
                ForEach([true, false], id: \.self) { enabled in
                    toggle(enabled ? "Enable" : "Disable", enabled: window?.canInspectPi == true, value: { window in
                        let application = window.application ?? RedEyeApplicationState.shared
                        return application.autoRetryEnabled(for: window.session.state.generation) == enabled
                    }, set: { window, _ in
                        guard window.canInspectPi else { return }
                        window.setAutoRetry(enabled)
                    })
                }
            }
            Menu("Queue Delivery Modes") {
                Menu("Send Next Turn Delivery") { queueModes(steering: true) }
                Menu("Send After Turn Delivery") { queueModes(steering: false) }
            }
            Menu("Suggested Draft") { MenuButtons(Self.prefillActions, window: window) }
            MenuButtons(Self.inspectionActions, window: window)
            Divider()
            MenuButtons(Self.historyActions, window: window)
            Divider()
            MenuButtons(Self.terminalActions, window: window)
            Button("Trust, Packages & Updates…") { showSettings(.trust) }
        }
    }

    private var workerActions: some View {
        let target = window?.menuWorker
        let ownsWorker = target?.ownsWorker == true
        let keepLive = target?.keepLive == true
        return Group {
            Toggle("Keep Session Warm", isOn: Binding(get: { keepLive }, set: { [weak window] enabled in
                guard let target = window?.menuWorker, target.ownsWorker else { return }
                target.keepLive = enabled
            }))
            .disabled(!ownsWorker)
            Button("End Background Session…") { [weak window] in
                guard let window else { return }
                Task { await window.endWorker() }
            }
            .disabled(!ownsWorker)
        }
    }

    private func queueModes(steering: Bool) -> some View {
        ForEach([QueueDeliveryMode.oneAtATime, .all], id: \.self) { mode in
            toggle(QueueDeliveryOption.displayLabel(for: mode.rawValue), enabled: window?.canInspectPi == true, value: { window in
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

    private func toggle(_ title: String, enabled: Bool, value: @escaping (WindowState) -> Bool,
                        set: @escaping (WindowState, Bool) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { [weak window] in window.map(value) ?? false }, set: { [weak window] enabled in
            if let window { set(window, enabled) }
        }))
        .disabled(!enabled)
    }

    private static let primaryActions: [MenuButton<WindowState>] = [
        MenuButton("Run Command…") { $0.presentation = .commands },
        MenuButton("Account & Sign-In Status…") { $0.presentation = .auth },
        handoff("Open in Terminal…", .open)
    ]

    private static let prefillActions: [MenuButton<WindowState>] = [
        MenuButton("Insert Suggested Draft", enabled: { $0.session.controls.pendingPrefill != nil }) { $0.session.acceptPrefill(true) },
        MenuButton("Dismiss Suggested Draft", enabled: { $0.session.controls.pendingPrefill != nil }) { $0.session.acceptPrefill(false) }
    ]

    private static let inspectionActions: [MenuButton<WindowState>] = [
        MenuButton("Inspect Context Messages", enabled: { $0.canInspectPi }) { $0.presentation = .messages },
        MenuButton("Diagnostics…") { $0.presentation = .diagnostics }
    ]

    private static let historyActions: [MenuButton<WindowState>] = [
        MenuButton("New Temporary Conversation") { $0.newTemporaryConversation() },
        MenuButton("Add History Folder…") { $0.addHistoryFolder() },
        MenuButton("Locate Missing Conversation…", enabled: { $0.menuLibraryRow?.isMissingFile == true }) { window in
            if let row = window.menuLibraryRow { window.locateMissingPin(row) }
        },
        handoff("Import Conversation in Terminal…", .importSession),
        handoff("Share Conversation in Terminal…", .share)
    ]

    private static let terminalActions: [MenuButton<WindowState>] = [
        handoff("Provider Sign-In…", .login),
        handoff("Provider Sign-Out…", .logout),
        handoff("Manage MCP Servers in Terminal…", .mcpManager),
        handoff("Manage Local Models in Terminal…", .llamaManager),
        handoff("Pi Resource Configuration…", .configuration),
        handoff("Reload Session in Terminal…", .reload)
    ]

    private static func handoff(_ title: String, _ operation: TerminalHandoffOperation) -> MenuButton<WindowState> {
        MenuButton(title, enabled: { $0.selectedWorkspacePath != nil }) { $0.presentHandoff(operation) }
    }
}
