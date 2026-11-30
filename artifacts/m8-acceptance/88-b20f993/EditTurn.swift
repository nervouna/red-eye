import AppKit
import SwiftUI
import RedEyeKit

@main @MainActor
struct ProductEditor {
    static func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }

    static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        let state = WindowState(preferencesStore: nil, sessionRegistry: SessionRegistry { _, _ in
            preconditionFailure("Measuring a draft must not start Pi")
        }, libraryEnvironment: [:])
        let host = NSHostingView(rootView: ConversationWorkspaceView(windowState: state))
        let size = NSSize(width: 930, height: 750)
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        win.contentView = host
        win.setContentSize(size)
        defer { win.contentView = nil }
        func settle() async throws {
            for _ in 0..<12 {
                host.superview?.layoutSubtreeIfNeeded()
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(12))
            }
        }
        try await settle()
        guard let editor = descendants(host).compactMap({ $0 as? NSTextView }).first(where: { $0.isEditable && $0.accessibilityLabel() == "Message composer" }),
              let scroll = editor.enclosingScrollView, win.makeFirstResponder(editor) else { throw CancellationError() }
        let count = Int(CommandLine.arguments[1])!
        let pattern = CommandLine.arguments[2] == "single" ? "North trail " : "North trail\n"
        let draft = String(repeating: pattern, count: count)
        print("empty", scroll.bounds.height, "modern", editor.textLayoutManager != nil)
        func measure(_ name: String, _ perform: () -> Void) async throws {
            let start = CFAbsoluteTimeGetCurrent()
            perform()
            let returned = CFAbsoluteTimeGetCurrent()
            host.superview?.layoutSubtreeIfNeeded()
            host.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            host.superview?.layoutSubtreeIfNeeded()
            host.layoutSubtreeIfNeeded()
            let next = CFAbsoluteTimeGetCurrent()
            try await settle()
            print(name, String(format: "native_call_ms=%.3f through_layout_turn_ms=%.3f", (returned-start)*1000, (next-start)*1000), "height", scroll.bounds.height, "modern", editor.textLayoutManager != nil, "insertion", editor.selectedRange().location)
            precondition(state.draftText == editor.string && win.firstResponder === editor)
        }
        try await measure("paste") { editor.insertText(draft, replacementRange: NSRange(location: 0, length: 0)) }
        precondition(scroll.frame.height == 180)
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        try await measure("single-edit-at-start") { editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        try await measure("narrow") { win.setContentSize(NSSize(width: 520, height: 750)) }
        try await measure("wide") { win.setContentSize(size) }
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count-1, length: 0))
        try await measure("single-edit-at-end") { editor.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        let all = NSRange(location: 0, length: editor.string.utf16.count)
        try await measure("replace-with-short") { editor.insertText("A🧭", replacementRange: all) }
        precondition(scroll.frame.height == 44 && editor.string == "A🧭")
        precondition(!win.isVisible && app.keyWindow == nil && editor.string == state.draftText)
    }
}
