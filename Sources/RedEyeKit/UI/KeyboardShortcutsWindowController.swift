import AppKit
import SwiftUI

@MainActor
final class KeyboardShortcutsWindowController {
    static let shared = KeyboardShortcutsWindowController()
    private(set) var window: NSWindow?

    func show() {
        let isNew = window == nil
        let window = ensureWindow()
        if isNew { window.center() }
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
    }

    @discardableResult
    func ensureWindow() -> NSWindow {
        if let window { return window }
        _ = NSApplication.shared
        let hosting = NSHostingController(
            rootView: KeyboardShortcutsView().modifier(RedEyeAppearanceModifier())
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 490),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true
        )
        window.title = "Keyboard Shortcuts"
        window.isReleasedWhenClosed = false
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: 650, height: 490))
        self.window = window
        return window
    }
}
