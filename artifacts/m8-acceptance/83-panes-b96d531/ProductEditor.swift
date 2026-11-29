import AppKit
import SwiftUI
@testable import RedEyeKit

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
        print("empty:", scroll.bounds.height, "TextKit 2:", editor.textLayoutManager != nil)
        editor.insertText(Array(repeating: "A🧭 native line", count: 20).joined(separator: "\n"), replacementRange: .init(location: 0, length: 0))
        try await settle()
        print("twenty lines:", scroll.bounds.height, "TextKit 2:", editor.textLayoutManager != nil)
        editor.insertText("x", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await settle()
        print("one character:", scroll.bounds.height, "same responder:", editor === win.firstResponder, "dormant:", state.session.controls.workerPhase == .dormant)
        precondition(!win.isVisible && app.keyWindow == nil && editor.string == state.draftText)
    }
}
