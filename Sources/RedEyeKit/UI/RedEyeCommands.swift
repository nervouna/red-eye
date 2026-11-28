import SwiftUI

public struct RedEyeCommands: Commands {
    public static let mainWindowID = "main"

    @FocusedValue(\.windowState) private var windowState
    @Environment(\.openWindow) private var openWindow

    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Conversation") {
                windowState?.newConversation()
            }
            .keyboardShortcut("n", modifiers: .command)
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
}
