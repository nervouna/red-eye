import AppKit
import SwiftUI

@MainActor
public final class NativeCommandMenus: NSObject, NSMenuDelegate, NSMenuItemValidation {
    @MainActor
    struct StockMenuAction {
        let target: AnyObject?
        let action: Selector
        let sender: NSMenuItem

        init?(item: NSMenuItem) {
            guard let action = item.action else { return nil }
            self.target = item.target as AnyObject?
            self.action = action
            self.sender = item
        }

        func invoke() {
            _ = NSApplication.shared.sendAction(action, to: target, from: sender)
        }
    }

    private struct Command {
        let refreshTitle: ((NSMenuItem, WindowState?) -> Void)?
        let validate: (NSMenuItem, WindowState?) -> Bool
        let perform: (WindowState?) -> Void
    }

    private let application: RedEyeApplicationState
    private let keyWindow: () -> NSWindow?
    private let windows = NSMapTable<NSWindow, ConversationMenuRegistrationView>.weakToWeakObjects()
    let installedMenuBars = NSHashTable<NSMenu>.weakObjects()
    private var openSettings: (() -> Void)?
    private var openShortcuts: (() -> Void)?
    var stockSettingsAction: StockMenuAction?
    var stockNewWindowAction: StockMenuAction?
    weak var removeAttachmentMenu: NSMenu?
    lazy var roots = [makeConversationMenu(), makeWorkspaceMenu(), makePiMenu()].map { makeSubmenuItem($0) }

    public convenience init(application: RedEyeApplicationState) {
        self.init(application: application, keyWindow: { NSApplication.shared.keyWindow })
    }

    init(application: RedEyeApplicationState, keyWindow: @escaping () -> NSWindow?) {
        self.application = application
        self.keyWindow = keyWindow
    }

    public func install(in mainMenu: NSMenu, before windowsMenu: NSMenu, helpMenu: NSMenu? = nil) {
        guard mainMenu.indexOfItem(withSubmenu: windowsMenu) >= 0 else { return }
        installStandardMenus(in: mainMenu, windowsMenu: windowsMenu, helpMenu: helpMenu)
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

    var conversation: WindowState? {
        guard let window = keyWindow(), window.attachedSheet == nil else { return nil }
        return windows.object(forKey: window)?.state
    }

    func setSettingsOpener(_ open: @escaping () -> Void) {
        openSettings = open
    }

    func setShortcutsOpener(_ open: @escaping () -> Void) {
        openShortcuts = open
    }

    var resolvedSettingsOpener: () -> Void {
        if let openSettings { return openSettings }
        if let stockSettingsAction { return { stockSettingsAction.invoke() } }
        return { [application] in SettingsWindowController.shared.show(application: application) }
    }

    var resolvedShortcutsOpener: () -> Void {
        openShortcuts ?? { KeyboardShortcutsWindowController.shared.show() }
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === removeAttachmentMenu {
            populateRemoveAttachmentMenu(menu)
            return
        }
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

    @objc func performCommand(_ item: NSMenuItem) {
        let command = item.representedObject as? Command
        command?.perform(conversation)
    }

    func makeSubmenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    func submenu(_ title: String, in parent: NSMenu) -> NSMenu {
        let menu = NSMenu(title: title)
        parent.addItem(makeSubmenuItem(menu))
        return menu
    }

    func add(_ title: String, to menu: NSMenu,
             keyEquivalent: String = "",
             modifiers: NSEvent.ModifierFlags = [.command],
             enabled: @escaping (WindowState) -> Bool = { _ in true },
             checked: ((WindowState) -> Bool)? = nil,
             action: @escaping (WindowState) -> Void) {
        add(title, to: menu, keyEquivalent: keyEquivalent, modifiers: modifiers,
            resolve: { $0 }, enabled: enabled, checked: checked, action: action)
    }

    func addGlobal(_ title: String, to menu: NSMenu,
                   keyEquivalent: String = "",
                   modifiers: NSEvent.ModifierFlags = [.command],
                   enabled: @escaping () -> Bool = { true },
                   action: @escaping () -> Void) {
        add(title, to: menu, keyEquivalent: keyEquivalent, modifiers: modifiers,
            resolve: { _ in () }, enabled: { _ in enabled() }, action: { _ in action() })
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
        add(title, to: menu, resolve: { [weak self] _ in self?.resolvedSettingsOpener }) { [weak self] open in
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

    func add<Target>(_ title: String, to menu: NSMenu,
                     keyEquivalent: String = "",
                     modifiers: NSEvent.ModifierFlags = [.command],
                     resolve: @escaping (WindowState?) -> Target?,
                     enabled: @escaping (Target) -> Bool = { _ in true },
                     checked: ((Target) -> Bool)? = nil,
                     alternateTitle: ((Target) -> String?)? = nil,
                     action: @escaping (Target) -> Void) {
        let item = makeItem(
            title,
            keyEquivalent: keyEquivalent,
            modifiers: modifiers,
            resolve: resolve,
            enabled: enabled,
            checked: checked,
            alternateTitle: alternateTitle,
            action: action
        )
        if alternateTitle != nil { menu.delegate = self }
        menu.addItem(item)
    }

    func makeItem(_ title: String,
                  keyEquivalent: String = "",
                  modifiers: NSEvent.ModifierFlags = [.command],
                  enabled: @escaping (WindowState) -> Bool = { _ in true },
                  checked: ((WindowState) -> Bool)? = nil,
                  action: @escaping (WindowState) -> Void) -> NSMenuItem {
        makeItem(
            title,
            keyEquivalent: keyEquivalent,
            modifiers: modifiers,
            resolve: { $0 },
            enabled: enabled,
            checked: checked,
            alternateTitle: nil,
            action: action
        )
    }

    func makeItem<Target>(_ title: String,
                          keyEquivalent: String = "",
                          modifiers: NSEvent.ModifierFlags = [.command],
                          resolve: @escaping (WindowState?) -> Target?,
                          enabled: @escaping (Target) -> Bool = { _ in true },
                          checked: ((Target) -> Bool)? = nil,
                          alternateTitle: ((Target) -> String?)? = nil,
                          action: @escaping (Target) -> Void) -> NSMenuItem {
        let updateTitle: ((NSMenuItem, Target?) -> Void)? = alternateTitle.map { alternate in
            { item, target in
                let currentTitle = target.flatMap(alternate) ?? title
                if item.title != currentTitle { item.title = currentTitle }
            }
        }
        let refreshTitle: ((NSMenuItem, WindowState?) -> Void)? = updateTitle.map { update in
            { item, window in update(item, resolve(window)) }
        }
        let item = NSMenuItem(title: title, action: #selector(performCommand(_:)), keyEquivalent: keyEquivalent)
        if !keyEquivalent.isEmpty { item.keyEquivalentModifierMask = modifiers }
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
        return item
    }
}
