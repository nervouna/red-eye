import AppKit
import SwiftUI

public struct RedEyeCommands: Commands {
    public static let mainWindowID = "main"

    @FocusedValue(\.windowState) private var windowState
    @Environment(\.openWindow) private var openWindow
    @MainActor private static var quitting = false

    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .appTermination) {
            Button("Quit Red Eye") { Self.requestQuit(from: windowState) }
                .keyboardShortcut("q", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Conversation") {
                windowState?.newConversation()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(windowState == nil)

            Button("Open Pi Conversation…") {
                Task { await windowState?.openConversation() }
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(windowState == nil)

            Button("New Window") {
                openWindow(id: Self.mainWindowID)
            }
            .keyboardShortcut("n", modifiers: [.shift, .command])
        }

        CommandGroup(after: .textEditing) {
            Divider()

            Button("Find in Conversation") {
                windowState?.findInConversation()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(windowState == nil)

            Button("Search Conversations") {
                windowState?.searchConversations()
            }
            .keyboardShortcut("f", modifiers: [.shift, .command])
            .disabled(windowState == nil)
        }

        CommandMenu("Conversation") {
            Button("Jump to Conversation Needing Input") { windowState?.jumpToNeedsInput() }
                .disabled((windowState?.backgroundNeedsInput.count ?? 0) == 0)
            Button("Stop Run") { windowState?.session.stopRun() }
                .disabled(windowState?.session.canStopRun != true)
            Button("Stop Shell Command") { windowState?.session.stopDirectShell() }
                .disabled(windowState?.session.controls.directShellCommandId == nil)
            Button("Copy Last Reply") {
                Task { await windowState?.copyLastReply() }
            }
            .disabled(windowState == nil)
        }

        CommandGroup(after: .sidebar) {
            Button("Show/Hide Conversations") {
                windowState?.toggleConversations()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(windowState == nil)

            Button("Show/Hide Session Info") {
                windowState?.toggleSessionInfo()
            }
            .keyboardShortcut("0", modifiers: [.option, .command])
            .disabled(windowState == nil)

            Divider()

            Button("Focus Composer") {
                windowState?.focusComposer()
            }
            .disabled(windowState == nil)
        }
    }

    @MainActor static func requestQuit(from windowState: WindowState?) {
        guard !quitting else { return }
        if SessionCoordinator.hasOwnedWorkers || windowState?.hasUnsentDrafts == true {
            let alert = NSAlert()
            alert.messageText = "Quit Red Eye?"
            alert.informativeText = "Pi workers will stop. Unsent drafts will not be saved."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        quitting = true
        Task {
            await SessionCoordinator.shutdownOwnedWorkers()
            NSApplication.shared.terminate(nil)
        }
    }
}
