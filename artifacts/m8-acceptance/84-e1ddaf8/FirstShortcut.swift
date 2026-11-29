import AppKit
import Foundation
@testable import RedEyeKit

@main
@MainActor
struct Check {
    static func main() {
        let app = NSApplication.shared
        precondition(app.keyWindow == nil)
        let menus = NativeCommandMenus(application: .shared)
        var opened: [String] = []
        menus.setSettingsOpener { opened.append(RedEyeApplicationState.shared.settingsTab.rawValue) }
        let bar = NSMenu(title: "Fixture")
        let windows = NSMenu(title: "Windows")
        let item = NSMenuItem()
        item.submenu = windows
        bar.addItem(item)
        menus.install(in: bar, before: windows)
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option], timestamp: 0, windowNumber: 0, context: nil, characters: "j", charactersIgnoringModifiers: "j", isARepeat: false, keyCode: 38)!
        let handled = bar.performKeyEquivalent(with: event)
        print("Native offscreen dispatch before any menu opening:", handled, "destination:", opened)
        precondition(handled && opened == ["defaults"])
    }
}
