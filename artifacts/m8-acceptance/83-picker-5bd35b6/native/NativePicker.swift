import AppKit
import SwiftUI
@testable import RedEyeKit

@main @MainActor
struct Check {
    static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        let size = NSSize(width: 950, height: 740)
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let container = NSView(frame: .init(origin: .zero, size: size))
        window.contentView = container
        defer { window.contentView = nil }
        let directory = FileManager.default.temporaryDirectory
        let file = directory.appendingPathComponent("Synthetic.jsonl")
        let worker = ScriptedSessionWorker(generation: 939, file: file)
        let registry = SessionRegistry { _, _ in worker }
        let state = WindowState(draftText: "A🧭 north trail", preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let session = state.session
        session.resumeSavedSession(sessionFile: file, workingDirectory: directory)
        await session.waitForLaunch()
        await session.waitForReconciliation()
        precondition(session.controls.workerPhase == .ready && session.selectedModel?["reasoning"]?.boolValue == false)
        let menus = NativeCommandMenus(application: .shared, keyWindow: { window })
        let bar = NSMenu(title: "Fixture")
        let standardWindow = NSMenu(title: "Window")
        bar.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = standardWindow
        menus.install(in: bar, before: standardWindow)
        container.addSubview(ConversationMenuRegistrationView(menus: menus, state: state))
        let menu = bar.item(withTitle: "Conversation")!.submenu!.item(withTitle: "Model & Context")!.submenu!
        func request(_ title: String) {
            menu.update()
            let i = menu.indexOfItem(withTitle: title)
            precondition(i >= 0 && menu.item(at: i)!.isEnabled)
            menu.performActionForItem(at: i)
        }
        request("Choose Thinking Level…")
        precondition(state.composerPicker == .thinking)
        let host = NSHostingView(rootView: ConversationWorkspaceView(windowState: state))
        host.frame = container.bounds
        container.addSubview(host)
        func settle() async throws {
            for _ in 0..<18 {
                container.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            precondition(!window.isVisible && app.keyWindow == nil)
        }
        func editor() -> NSTextView? {
            views(host).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Message composer" }
        }
        func show(_ stage: String) async {
            let commands = await worker.commands.map(\.wireType)
            let searches = app.windows.compactMap(\.contentView).flatMap(views).compactMap { ($0 as? NSSearchField)?.accessibilityLabel() }
            print(stage, "request", state.composerPicker?.rawValue ?? "nil", "searches", searches, "hostVisible", window.isVisible, "visibleWindows", app.windows.filter(\.isVisible).count, "levelLoads", commands.filter { $0 == "get_available_thinking_levels" }.count, "modelLoads", commands.filter { $0 == "get_available_models" }.count)
        }
        try await settle()
        await show("before-mount menu dispatch, hidden thinking button")
        guard let ed = editor() else { exit(3) }
        precondition(state.composerPicker == .thinking && window.makeFirstResponder(ed))
        ed.setSelectedRange(NSRange(location: 4, length: 5))
        request("Choose Model…")
        try await settle()
        await show("switch to model")
        precondition(editor() === ed && ed.selectedRange() == NSRange(location: 4, length: 5))
        state.composerPicker = nil
        request("Choose Thinking Level…")
        try await settle()
        await show("reopen thinking")
        state.composerPicker = nil
        try await settle()
        precondition(window.firstResponder === ed && editor() === ed && ed.selectedRange() == NSRange(location: 4, length: 5))
        ed.insertText("south", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(state.draftText == "A🧭 south trail" && ed.selectedRange() == NSRange(location: 9, length: 0))
        print("same editor; selected native replacement:", state.draftText, ed.selectedRange())
        await registry.shutdownAllWorkers()
        precondition(!window.isVisible && app.keyWindow == nil)
    }
}
