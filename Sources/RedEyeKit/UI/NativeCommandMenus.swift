import AppKit
import SwiftUI

@MainActor
public final class NativeCommandMenus: NSObject, NSMenuDelegate, NSMenuItemValidation {
    private struct Command {
        let refreshTitle: ((NSMenuItem, WindowState?) -> Void)?
        let validate: (NSMenuItem, WindowState?) -> Bool
        let perform: (WindowState?) -> Void
    }

    private let application: RedEyeApplicationState
    private let keyWindow: () -> NSWindow?
    private let windows = NSMapTable<NSWindow, ConversationMenuRegistrationView>.weakToWeakObjects()
    private var openSettings: (() -> Void)?
    private lazy var roots = [makeConversationMenu(), makeWorkspaceMenu(), makePiMenu()].map { menuItem($0) }

    public convenience init(application: RedEyeApplicationState) {
        self.init(application: application, keyWindow: { NSApplication.shared.keyWindow })
    }

    init(application: RedEyeApplicationState, keyWindow: @escaping () -> NSWindow?) {
        self.application = application
        self.keyWindow = keyWindow
    }

    public func install(in mainMenu: NSMenu, before windowsMenu: NSMenu) {
        guard mainMenu.indexOfItem(withSubmenu: windowsMenu) >= 0 else { return }
        for root in roots where root.menu !== mainMenu {
            root.menu?.removeItem(root)
            let index = mainMenu.indexOfItem(withSubmenu: windowsMenu)
            mainMenu.insertItem(root, at: index)
        }
    }

    public func conversationRegistration(for state: WindowState) -> some View {
        ConversationMenuRegistration(menus: self, state: state)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    func register(_ owner: ConversationMenuRegistrationView, in window: NSWindow) {
        windows.setObject(owner, forKey: window)
    }

    func unregister(_ owner: ConversationMenuRegistrationView, from window: NSWindow) {
        guard windows.object(forKey: window) === owner else { return }
        windows.removeObject(forKey: window)
    }

    private var conversation: WindowState? {
        guard let window = keyWindow(), window.attachedSheet == nil else { return nil }
        return windows.object(forKey: window)?.state
    }

    func setSettingsOpener(_ open: @escaping () -> Void) {
        openSettings = open
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        let window = conversation
        for item in menu.items {
            let command = item.representedObject as? Command
            command?.refreshTitle?(item, window)
        }
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let command = menuItem.representedObject as? Command else { return false }
        return command.validate(menuItem, conversation)
    }

    @objc private func performCommand(_ item: NSMenuItem) {
        let command = item.representedObject as? Command
        command?.perform(conversation)
    }

    private func menuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    func submenu(_ title: String, in parent: NSMenu) -> NSMenu {
        let menu = NSMenu(title: title)
        parent.addItem(menuItem(menu))
        return menu
    }

    func add(_ title: String, to menu: NSMenu,
             enabled: @escaping (WindowState) -> Bool = { _ in true },
             checked: ((WindowState) -> Bool)? = nil,
             action: @escaping (WindowState) -> Void) {
        add(title, to: menu, resolve: { $0 }, enabled: enabled, checked: checked, action: action)
    }

    func addForRow(_ title: String, to menu: NSMenu,
                   alternateTitle: ((LibraryConversationRow) -> String?)? = nil,
                   enabled: @escaping (LibraryConversationRow) -> Bool = { _ in true },
                   action: @escaping (WindowState, LibraryConversationRow) -> Void) {
        typealias Selection = (window: WindowState, row: LibraryConversationRow)
        add(title, to: menu, resolve: { window -> Selection? in
            guard let window, let row = window.menuLibraryRow else { return nil }
            return (window, row)
        }, enabled: { enabled($0.row) }, alternateTitle: alternateTitle.map { alternate in
            { alternate($0.row) }
        }) { selection in
            action(selection.window, selection.row)
        }
    }

    func addForWorker(_ title: String, to menu: NSMenu, checked: ((SessionCoordinator) -> Bool)? = nil,
                      action: @escaping (WindowState, LibraryConversationRow, SessionCoordinator) -> Void) {
        typealias Selection = (window: WindowState, row: LibraryConversationRow, worker: SessionCoordinator)
        add(title, to: menu, resolve: { window -> Selection? in
            guard let window, let row = window.menuLibraryRow, let worker = window.libraryCoordinator(row) else { return nil }
            return (window, row, worker)
        }, enabled: { $0.worker.ownsWorker }, checked: checked.map { value in
            { value($0.worker) }
        }) { selection in
            action(selection.window, selection.row, selection.worker)
        }
    }

    func addSettings(_ title: String, tab: SettingsTab, to menu: NSMenu) {
        add(title, to: menu, resolve: { [weak self] _ in self?.openSettings }) { [weak self] open in
            self?.application.settingsTab = tab
            open()
        }
    }

    func performAsync(in window: WindowState, row: LibraryConversationRow? = nil,
                      action: @escaping (WindowState) async -> Void) {
        let binding = window.bindingIdentity
        let generation = row.flatMap { window.libraryCoordinator($0)?.state.generation }
        Task { [weak self, weak window] in
            guard let window, self?.conversation === window, window.bindingIdentity == binding else { return }
            if let row {
                guard window.menuLibraryRow?.id == row.id, window.libraryCoordinator(row)?.state.generation == generation else { return }
            }
            await action(window)
        }
    }

    private func add<Target>(_ title: String, to menu: NSMenu,
                             resolve: @escaping (WindowState?) -> Target?,
                             enabled: @escaping (Target) -> Bool = { _ in true },
                             checked: ((Target) -> Bool)? = nil,
                             alternateTitle: ((Target) -> String?)? = nil,
                             action: @escaping (Target) -> Void) {
        let updateTitle: ((NSMenuItem, Target?) -> Void)? = alternateTitle.map { alternate in
            { item, target in
                let currentTitle = target.flatMap(alternate) ?? title
                if item.title != currentTitle { item.title = currentTitle }
            }
        }
        let refreshTitle: ((NSMenuItem, WindowState?) -> Void)? = updateTitle.map { update in
            { item, window in update(item, resolve(window)) }
        }
        if refreshTitle != nil { menu.delegate = self }
        let item = NSMenuItem(title: title, action: #selector(performCommand(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = Command(refreshTitle: refreshTitle, validate: { item, window in
            let target = resolve(window)
            updateTitle?(item, target)
            if let checked { item.state = target.map(checked) == true ? .on : .off }
            return target.map(enabled) == true
        }, perform: { window in
            guard let target = resolve(window), enabled(target) else { return }
            action(target)
        })
        menu.addItem(item)
    }
}
