import AppKit
import SwiftUI

@MainActor
final class KeyboardShortcutsWindowController {
    static let shared = KeyboardShortcutsWindowController()
    private(set) var window: NSWindow?

    func show() {
        let window = ensureWindow()
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
    }

    @discardableResult
    func ensureWindow() -> NSWindow {
        if let window { return window }
        let hosting = NSHostingController(
            rootView: KeyboardShortcutsView().modifier(RedEyeAppearanceModifier())
        )
        let window = NSWindow(contentViewController: hosting)
        window.title = "Keyboard Shortcuts"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 650, height: 490))
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        return window
    }
}
