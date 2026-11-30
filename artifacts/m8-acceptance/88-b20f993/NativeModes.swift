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
        let shouldBeModern = CommandLine.arguments[1] == "modern"
        let mode = editor.textLayoutManager != nil
        print("initial modern", mode, "height", scroll.bounds.height)
        guard mode == shouldBeModern else { print("unexpected native editing capability"); exit(1) }
        let prefix = String(repeating: "🧭 north trail\n", count: 40)
        let original = prefix + "early trail"
        editor.insertText(original, replacementRange: NSRange(location: 0, length: 0))
        try await settle()
        let origin = prefix.utf16.count
        let replace = NSRange(location: origin, length: 5)
        editor.setSelectedRange(replace)
        editor.scrollRangeToVisible(replace)
        try await settle()
        precondition(scroll.bounds.height == 180 && scroll.documentVisibleRect.minY > 0)
        editor.setMarkedText("候補", selectedRange: .init(location: 2, length: 0), replacementRange: replace)
        try await settle()
        win.setContentSize(NSSize(width: 480, height: 750))
        try await settle()
        precondition(editor.hasMarkedText() && editor.markedRange() == NSRange(location: origin, length: 2))
        precondition(state.draftText == original && win.firstResponder === editor && scroll.frame.height == 180)
        print("during resize, mark", editor.markedRange(), "height", scroll.frame.height, "modern", editor.textLayoutManager != nil, "content unchanged", state.draftText == original)
        editor.insertText("南", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settle()
        precondition(!editor.hasMarkedText() && state.draftText == prefix + "南 trail")
        precondition(editor.selectedRange() == NSRange(location: origin + 1, length: 0) && win.firstResponder === editor)
        precondition((editor.textLayoutManager != nil) == shouldBeModern)
        print("committed once", editor.selectedRange(), "same responder", win.firstResponder === editor)
        if CommandLine.arguments.count > 2 {
            guard editor.layoutManager != nil, editor.textLayoutManager == nil else { print("could not enter native compatibility mode"); exit(1) }
            editor.insertText("short", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await settle()
            precondition(scroll.frame.height == 44)
            editor.insertText("\nNorth\nEast\nSouth\n", replacementRange: editor.selectedRange())
            try await settle()
            let h = scroll.frame.height
            precondition(h > 44 && h < 180)
            editor.insertText("X", replacementRange: editor.selectedRange())
            try await settle()
            precondition(scroll.frame.height == h)
            print("legacy fallback, trailing newline then glyph", h, scroll.frame.height)
        }
        precondition(!win.isVisible && app.keyWindow == nil && editor.string == state.draftText)
    }
}
