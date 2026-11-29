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
        let showSettings = settingsAction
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
        CommandMenu("Conversation") { ConversationMenu(window: windowState, showSettings: showSettings) }
        CommandMenu("Workspace") { WorkspaceMenu(window: windowState) }
        CommandMenu("Pi") { PiMenu(window: windowState, showSettings: showSettings) }
        CommandGroup(replacing: .help) { helpMenu }
    }

    private var fileMenu: some View {
        Group {
            Button("New Conversation") {
                if let windowState { windowState.newConversation() }
                else { openWindow(id: Self.mainWindowID) }
            }
            .keyboardShortcut("n")
            Button("New Window") { openWindow(id: Self.mainWindowID) }
                .keyboardShortcut("n", modifiers: [.shift, .command])
            Divider()
            item("Open Conversation…") { window in Task { await window.openConversation() } }.keyboardShortcut("o")
            item("Continue Latest") { window in Task { await window.continueLatest() } }
            item("Reveal Conversation File", enabled: windowState?.menuLibraryRow?.sessionFile != nil) { window in
                if let row = window.menuLibraryRow { window.revealLibraryFile(row) }
            }
            Divider()
            item("Export HTML…", enabled: ready) { window in Task { await window.exportHTML() } }
            item("Export Conversation Data…", enabled: idle && windowState?.session.controls.sessionFile != nil) { window in
                Task { await window.exportActiveBranch() }
            }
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
            Divider()
            item("Copy Selected Message", enabled: windowState?.selectedTranscriptRow != nil) {
                if let row = $0.selectedTranscriptRow { copyToPasteboard(row.copyableText) }
            }
            item("Copy Last Reply", enabled: ready || windowState?.session.transcript.authoritativeRows.isEmpty == false) { window in
                Task { await window.copyLastReply() }
            }
            Divider()
            item("Attach File…") { $0.attachFilesFromMenu() }
            item("Insert Path…") { $0.insertPathRequest += 1 }
            item("Paste Image") { _ = $0.pasteComposerImage() }
            Menu("Remove Attachment") {
                if let window = windowState {
                    let target = window.session
                    ForEach(target.attachments) { attachment in
                        Button(attachment.displayName) { target.removeAttachment(attachment.id) }
                    }
                }
            }
            .disabled(windowState?.session.attachments.isEmpty != false)
            item("Edit Draft Externally…") { $0.presentation = .draftEditor }
        }
    }

    private var viewMenu: some View {
        Group {
            item("Show/Hide Sidebar") { $0.toggleConversations() }
                .keyboardShortcut("s", modifiers: [.control, .command])
            item("Show/Hide Inspector") { $0.toggleSessionInfo() }
                .keyboardShortcut("0", modifiers: [.option, .command])
            item("Show Context Details") { $0.revealInspector(.context) }
            item("Focus Composer") { $0.focusComposer() }
            Divider()
            Menu("Library") { libraryMenu }
            Menu("Transcript") {
                item("Jump to Latest") { $0.transcriptNavigation = TranscriptNavigation(destination: .latest) }
                item("Previous Message") { $0.transcriptNavigation = TranscriptNavigation(destination: .previousPrompt) }
                item("Next Message") { $0.transcriptNavigation = TranscriptNavigation(destination: .nextPrompt) }
                toggle("Show Thinking", value: { $0.showThinking }, set: { $0.showThinking = $1 })
                item("Expand Steps") { $0.setAllToolResultsExpanded(true) }
                item("Collapse Steps") { $0.setAllToolResultsExpanded(false) }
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

    private var helpMenu: some View {
        Group {
            Button("Keyboard Shortcuts…") { openWindow(id: Self.shortcutsWindowID) }
            Button("Pi Help") {
                if let url = URL(string: "https://github.com/earendil-works/pi") { openSafeHTTPS(url) }
            }
            item("Installed Release Notes") { window in Task { await window.showReleaseNotes() } }
            item("Report a Bug…") { window in
                let directory = window.session.controls.workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser
                window.presentHandoff(.bug, directory: directory)
            }
        }
    }

    private var ready: Bool { windowState?.canInspectPi == true }
    private var idle: Bool { windowState?.canModifyBinding == true }
    private var hasTranscriptQuery: Bool { windowState?.transcriptSearchQuery.isEmpty == false }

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

    private var settingsAction: (SettingsTab) -> Void {
        let openSettings = openSettings
        return { tab in
            RedEyeApplicationState.shared.settingsTab = tab
            openSettings()
        }
    }

    @MainActor static func requestQuit() { NSApplication.shared.terminate(nil) }
}
