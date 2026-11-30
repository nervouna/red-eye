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
    @State private var anchor = PopupAnchor()

    var body: some View {
        Button {
            popUp()
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .background {
            PopupAnchorRepresentable(anchor: anchor)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func popUp() {
        guard let view = anchor.view, view.window != nil else { return }
        let menu = makeMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }
}

@MainActor
private final class PopupAnchor {
    weak var view: NSView?
}

private struct PopupAnchorRepresentable: NSViewRepresentable {
    let anchor: PopupAnchor

    func makeNSView(context: Context) -> FlippedAnchorNSView {
        let view = FlippedAnchorNSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: FlippedAnchorNSView, context: Context) {
        anchor.view = nsView
    }
}

private final class FlippedAnchorNSView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
