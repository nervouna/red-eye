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
        func anchor(_ kind: ComposerPicker, _ at: ComposerPicker) -> PickerProbe.Entry {
            guard let item = PickerProbe.latest, item.kind == kind, item.anchor == at,
                  item.draft == state.activeDraftHandle, item.binding.wrappedValue else { fatalError("no matching live binding at the real anchor") }
            return item
        }
        try await settle()
        let fallback = anchor(.thinking, .model)
        await show("pre-existing menu request, actual fallback binding on model")
        guard let ed = editor(), window.makeFirstResponder(ed) else { exit(3) }
        ed.setSelectedRange(NSRange(location: 4, length: 5))

        request("Choose Model…")
        fallback.binding.wrappedValue = false
        precondition(state.composerPicker == .model)
        try await settle()
        let model = anchor(.model, .model)
        precondition(fallback.id != model.id && !fallback.binding.wrappedValue)
        model.binding.wrappedValue = false
        precondition(state.composerPicker == nil)
        request("Choose Model…")
        model.binding.wrappedValue = false
        precondition(state.composerPicker == .model)
        try await settle()
        let reissued = anchor(.model, .model)
        model.binding.wrappedValue = false
        precondition(reissued.id != model.id && state.composerPicker == .model && reissued.binding.wrappedValue)
        print("same-kind dismiss/reissue in one turn; old binding cannot clear the new request")

        request("Choose Thinking Level…")
        try await settle()
        let noThinkingButton = anchor(.thinking, .model)
        await worker.setReasoningFixture(true)
        _ = try await session.setModel(provider: "fixture-provider", modelId: "fixture")
        try await settle()
        precondition(session.selectedModel?["reasoning"]?.boolValue == true)
        let ownThinkingButton = anchor(.thinking, .thinking)
        noThinkingButton.binding.wrappedValue = false
        precondition(ownThinkingButton.id != noThinkingButton.id && state.composerPicker == .thinking)
        precondition(editor() === ed && window.firstResponder === ed && ed.selectedRange() == NSRange(location: 4, length: 5))
        ed.insertText("south", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(state.draftText == "A🧭 south trail" && ed.selectedRange() == NSRange(location: 9, length: 0))
        print("same request moved to the thinking button; old fallback dismissal ignored; same editor and UTF-16 replacement")

        let oldDraft = state.activeDraftHandle
        state.newConversation()
        precondition(oldDraft != state.activeDraftHandle && state.composerPicker == nil)
        state.composerPicker = .thinking
        ownThinkingButton.binding.wrappedValue = false
        precondition(state.composerPicker == .thinking)
        try await settle()
        let newDraft = anchor(.thinking, .thinking)
        ownThinkingButton.binding.wrappedValue = false
        precondition(newDraft.id != ownThinkingButton.id && newDraft.binding.wrappedValue && state.composerPicker == .thinking)
        newDraft.binding.wrappedValue = false
        precondition(state.composerPicker == nil && state.draftText == "" && session.draftText == "A🧭 south trail")
        precondition(!app.windows.contains(where: \.isVisible))
        print("new draft owns its request; stale dismissal ignored and current dismissal cleared it; zero visible windows")
        await registry.shutdownAllWorkers()
        precondition(!window.isVisible && app.keyWindow == nil)
    }
}
