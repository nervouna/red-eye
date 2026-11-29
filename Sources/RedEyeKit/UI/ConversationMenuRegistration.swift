import AppKit
import SwiftUI

struct ConversationMenuRegistration: NSViewRepresentable {
    let menus: NativeCommandMenus
    let state: WindowState

    func makeNSView(context: Context) -> ConversationMenuRegistrationView {
        ConversationMenuRegistrationView(menus: menus, state: state)
    }

    func updateNSView(_ view: ConversationMenuRegistrationView, context: Context) {
        view.state = state
    }

    static func dismantleNSView(_ view: ConversationMenuRegistrationView, coordinator: ()) {
        view.unregister()
    }
}

final class ConversationMenuRegistrationView: NSView {
    weak var state: WindowState?
    private weak var menus: NativeCommandMenus?
    private weak var registeredWindow: NSWindow?

    init(menus: NativeCommandMenus, state: WindowState) {
        self.menus = menus
        self.state = state
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        unregister()
        guard let window else { return }
        menus?.register(self, in: window)
        registeredWindow = window
    }

    func unregister() {
        guard let registeredWindow else { return }
        menus?.unregister(self, from: registeredWindow)
        self.registeredWindow = nil
    }
}
