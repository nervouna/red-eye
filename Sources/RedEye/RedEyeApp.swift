import AppKit
import RedEyeKit
import SwiftUI

@main
struct RedEyeApp: App {
    @NSApplicationDelegateAdaptor(RedEyeAppDelegate.self) private var delegate
    private let application = RedEyeApplicationState.shared

    var body: some Scene {
        WindowGroup(id: RedEyeCommands.mainWindowID) {
            ConversationWindow(application: application, menus: delegate.menus)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .commands { RedEyeCommands(nativeMenus: delegate.menus) }

        Settings {
            SettingsView(application: application)
        }

        Window("Keyboard Shortcuts", id: RedEyeCommands.shortcutsWindowID) {
            KeyboardShortcutsView().modifier(RedEyeAppearanceModifier())
        }
        .defaultSize(width: 650, height: 490)
        .commandsRemoved()
    }
}

private struct ConversationWindow: View {
    @StateObject private var state: State
    private let menus: NativeCommandMenus

    init(application: RedEyeApplicationState, menus: NativeCommandMenus) {
        _state = StateObject(wrappedValue: State(application: application))
        self.menus = menus
    }

    var body: some View {
        RedEyeRootView(windowState: state.window)
            .modifier(RedEyeAppearanceModifier())
            .background { menus.conversationRegistration(for: state.window) }
    }

    @MainActor
    private final class State: ObservableObject {
        let window: WindowState

        init(application: RedEyeApplicationState) {
            window = WindowState(sessionRegistry: application.registry, application: application)
        }
    }
}

@MainActor
private final class RedEyeAppDelegate: NSObject, NSApplicationDelegate {
    let menus = NativeCommandMenus(application: .shared)
    private var terminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let app = notification.object as? NSApplication,
              let mainMenu = app.mainMenu, let windowsMenu = app.windowsMenu else { return }
        menus.install(in: mainMenu, before: windowsMenu)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        let registry = RedEyeApplicationState.shared.registry
        let summary = registry.quitConfirmationSummary()
        terminating = true
        if summary.activeRuns > 0 || summary.unsentDrafts > 0 {
            let alert = NSAlert()
            alert.messageText = "Quit Red Eye?"
            alert.informativeText = "Active conversations: \(summary.activeRuns). Unsent drafts: \(summary.unsentDrafts). Quitting stops active conversations and discards unsent drafts."
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
            alert.addButton(withTitle: "Quit").keyEquivalent = ""
            guard alert.runModal() == .alertSecondButtonReturn else {
                terminating = false
                return .terminateCancel
            }
        }
        Task {
            await registry.shutdownAllWorkers()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
