import AppKit
import SwiftUI

enum NativePopupMenu {
    @MainActor
    static func makeItem(
        _ title: String,
        isEnabled: Bool = true,
        isChecked: Bool = false,
        action: @escaping () -> Void
    ) -> NSMenuItem {
        let target = NativePopupMenuTarget(isEnabled: isEnabled, action: action)
        let item = NSMenuItem(
            title: title,
            action: #selector(NativePopupMenuTarget.invokeMenuItem(_:)),
            keyEquivalent: ""
        )
        item.target = target
        item.representedObject = target
        item.state = isChecked ? .on : .off
        item.isEnabled = isEnabled
        return item
    }

    @MainActor
    static func makeSubmenuItem(_ title: String, submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    @MainActor
    static func popupLocation(
        currentEvent: NSEvent?,
        keyWindow: NSWindow?,
        mouseLocation: NSPoint
    ) -> (view: NSView, point: NSPoint)? {
        if let currentEvent,
           isMouseEvent(currentEvent),
           let contentView = currentEvent.window?.contentView {
            let point = contentView.convert(currentEvent.locationInWindow, from: nil)
            return (contentView, point)
        }
        if let keyWindow, let contentView = keyWindow.contentView {
            let windowPoint = keyWindow.convertPoint(fromScreen: mouseLocation)
            let point = contentView.convert(windowPoint, from: nil)
            return (contentView, point)
        }
        return nil
    }

    private static func isMouseEvent(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown, .leftMouseUp,
             .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp,
             .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return true
        default:
            return false
        }
    }
}

@MainActor
private final class NativePopupMenuTarget: NSObject, NSMenuItemValidation {
    private let enabled: Bool
    private let action: () -> Void

    init(isEnabled: Bool, action: @escaping () -> Void) {
        self.enabled = isEnabled
        self.action = action
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        enabled
    }

    @objc func invokeMenuItem(_ sender: NSMenuItem?) {
        guard enabled else { return }
        action()
    }
}

struct NativePopupMenuButton<Label: View>: View {
    let makeMenu: () -> NSMenu
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button {
            popUp()
        } label: {
            label()
        }
        .buttonStyle(.plain)
    }

    private func popUp() {
        guard let target = NativePopupMenu.popupLocation(
            currentEvent: NSApplication.shared.currentEvent,
            keyWindow: NSApplication.shared.keyWindow,
            mouseLocation: NSEvent.mouseLocation
        ) else { return }
        makeMenu().popUp(positioning: nil, at: target.point, in: target.view)
    }
}
