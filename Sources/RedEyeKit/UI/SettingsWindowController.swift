import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private(set) var window: NSWindow?
    private var hasCentered = false

    func show(application: RedEyeApplicationState = .shared) {
        let isNew = window == nil
        let window = ensureWindow(application: application)
        if !isNew, let hosting = window.contentViewController as? NSHostingController<SettingsView> {
            hosting.rootView = SettingsView(application: application)
        }
        if !hasCentered {
            hasCentered = true
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
    }

    @discardableResult
    func ensureWindow(application: RedEyeApplicationState = .shared) -> NSWindow {
        if let window { return window }
        _ = NSApplication.shared
        let hosting = NSHostingController(rootView: SettingsView(application: application))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 500),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: true
        )
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: 680, height: 500))
        self.window = window
        return window
    }
}
