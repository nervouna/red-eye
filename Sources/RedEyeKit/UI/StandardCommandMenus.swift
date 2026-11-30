import AppKit

extension NativeCommandMenus {
    func installStandardMenus(in mainMenu: NSMenu, windowsMenu: NSMenu, helpMenu: NSMenu?) {
        guard !installedMenuBars.contains(mainMenu) else { return }
        installedMenuBars.add(mainMenu)

        var excluded = Set(roots.compactMap(\.submenu).map(ObjectIdentifier.init))
        excluded.insert(ObjectIdentifier(windowsMenu))

        if let appMenu = locateAppMenu(in: mainMenu, excluding: excluded) {
            excluded.insert(ObjectIdentifier(appMenu))
            populateAppMenu(appMenu)
        }
        if let fileMenu = locateMenu(in: mainMenu, excluding: excluded, fallbackTitle: "File", matching: isFileMenuItem) {
            excluded.insert(ObjectIdentifier(fileMenu))
            populateFileMenu(fileMenu)
        }
        let editMenu = locateMenu(in: mainMenu, excluding: excluded, fallbackTitle: "Edit", matching: isEditMenuItem)
        if let editMenu {
            excluded.insert(ObjectIdentifier(editMenu))
            populateEditMenu(editMenu)
        }
        if let viewMenu = locateViewMenu(in: mainMenu, editMenu: editMenu, windowsMenu: windowsMenu, excluding: excluded) {
            excluded.insert(ObjectIdentifier(viewMenu))
            populateViewMenu(viewMenu)
        }
        if let resolvedHelpMenu = locateHelpMenu(in: mainMenu, explicit: helpMenu, windowsMenu: windowsMenu, excluding: excluded) {
            populateHelpMenu(resolvedHelpMenu)
        }
    }

    private func locateAppMenu(in mainMenu: NSMenu, excluding excluded: Set<ObjectIdentifier>) -> NSMenu? {
        guard let first = mainMenu.items.first?.submenu,
              !excluded.contains(ObjectIdentifier(first)) else { return nil }
        let reservedTitles: Set<String> = ["File", "Edit", "View", "Window", "Help"]
        let hasAppSelector = containsItem(in: first) { item in
            item.action == #selector(NSApplication.terminate(_:))
                || item.action == #selector(NSApplication.hide(_:))
                || item.action == #selector(NSApplication.orderFrontStandardAboutPanel(_:))
                || isCommandComma(item)
        }
        return (hasAppSelector || !reservedTitles.contains(first.title)) ? first : nil
    }

    private func locateMenu(
        in mainMenu: NSMenu,
        excluding excluded: Set<ObjectIdentifier>,
        fallbackTitle: String,
        matching predicate: (NSMenuItem) -> Bool
    ) -> NSMenu? {
        let candidates = mainMenu.items.compactMap { item -> (item: NSMenuItem, submenu: NSMenu)? in
            guard let submenu = item.submenu, !excluded.contains(ObjectIdentifier(submenu)) else { return nil }
            return (item, submenu)
        }
        if let match = candidates.first(where: { containsItem(in: $0.submenu, where: predicate) }) {
            return match.submenu
        }
        return candidates.first { $0.submenu.title == fallbackTitle || $0.item.title == fallbackTitle }?.submenu
    }

    private func locateViewMenu(
        in mainMenu: NSMenu,
        editMenu: NSMenu?,
        windowsMenu: NSMenu,
        excluding excluded: Set<ObjectIdentifier>
    ) -> NSMenu? {
        if let matched = locateMenu(in: mainMenu, excluding: excluded, fallbackTitle: "View", matching: isViewMenuItem) {
            return matched
        }
        guard let editMenu else { return nil }
        let editIndex = mainMenu.indexOfItem(withSubmenu: editMenu)
        let windowsIndex = mainMenu.indexOfItem(withSubmenu: windowsMenu)
        guard editIndex >= 0, windowsIndex > editIndex + 1 else { return nil }
        return mainMenu.items[(editIndex + 1)..<windowsIndex].compactMap(\.submenu).first {
            !excluded.contains(ObjectIdentifier($0))
        }
    }

    private func locateHelpMenu(
        in mainMenu: NSMenu,
        explicit helpMenu: NSMenu?,
        windowsMenu: NSMenu,
        excluding excluded: Set<ObjectIdentifier>
    ) -> NSMenu? {
        if let helpMenu,
           !excluded.contains(ObjectIdentifier(helpMenu)),
           mainMenu.indexOfItem(withSubmenu: helpMenu) >= 0 {
            return helpMenu
        }
        let candidates = mainMenu.items.compactMap { item -> (item: NSMenuItem, submenu: NSMenu)? in
            guard let submenu = item.submenu, !excluded.contains(ObjectIdentifier(submenu)) else { return nil }
            return (item, submenu)
        }
        if let named = candidates.first(where: { $0.submenu.title == "Help" || $0.item.title == "Help" }) {
            return named.submenu
        }
        let windowsIndex = mainMenu.indexOfItem(withSubmenu: windowsMenu)
        if windowsIndex >= 0,
           mainMenu.items.count - 1 > windowsIndex,
           let trailing = mainMenu.items.last?.submenu,
           !excluded.contains(ObjectIdentifier(trailing)) {
            return trailing
        }
        return nil
    }

    private func containsItem(in menu: NSMenu, where predicate: (NSMenuItem) -> Bool) -> Bool {
        for item in menu.items {
            if predicate(item) { return true }
            if let submenu = item.submenu, containsItem(in: submenu, where: predicate) { return true }
        }
        return false
    }

    private func isCommandComma(_ item: NSMenuItem) -> Bool {
        item.keyEquivalent == "," && modifierMask(of: item) == .command
    }

    private func isFileMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(NSWindow.performClose(_:)) { return true }
        let key = item.keyEquivalent.lowercased()
        return (key == "w" || key == "n") && modifierMask(of: item) == .command
    }

    private func isEditMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(NSText.paste(_:)) || item.action == #selector(NSText.copy(_:))
    }

    private func isViewMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(NSWindow.toggleFullScreen(_:))
            || item.action == #selector(NSWindow.toggleTabBar(_:))
            || item.action == #selector(NSWindow.toggleTabOverview(_:))
    }

    private func modifierMask(of item: NSMenuItem) -> NSEvent.ModifierFlags {
        item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
    }

    private func populateAppMenu(_ appMenu: NSMenu) {
        guard !captureSettingsAction(from: appMenu) else { return }
        let insertionIndex = settingsInsertionIndex(in: appMenu)
        var items: [NSMenuItem] = []
        if insertionIndex > 0, !appMenu.items[insertionIndex - 1].isSeparatorItem {
            items.append(.separator())
        }
        items.append(
            makeItem(
                "Settings…",
                keyEquivalent: ",",
                modifiers: [.command],
                resolve: { [weak self] _ in self?.resolvedSettingsOpener },
                action: { $0() }
            )
        )
        if insertionIndex < appMenu.numberOfItems, !appMenu.items[insertionIndex].isSeparatorItem {
            items.append(.separator())
        }
        for (offset, item) in items.enumerated() {
            appMenu.insertItem(item, at: insertionIndex + offset)
        }
    }

    private func settingsInsertionIndex(in appMenu: NSMenu) -> Int {
        if let aboutIndex = appMenu.items.firstIndex(where: isAboutMenuItem) {
            return aboutIndex + 1
        }
        return 0
    }

    private func isAboutMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(NSApplication.orderFrontStandardAboutPanel(_:))
            || item.title.hasPrefix("About ")
            || item.title == "About"
    }

    @discardableResult
    private func captureSettingsAction(from appMenu: NSMenu) -> Bool {
        let match = appMenu.items.first { isCommandComma($0) }
            ?? appMenu.items.first { ["Settings…", "Settings...", "Preferences…"].contains($0.title) }
        guard let match else { return false }
        stockSettingsAction = StockMenuAction(item: match)
        return true
    }

    private func captureNewWindowAction(from fileMenu: NSMenu) {
        let match = fileMenu.items.first { item in
            item.keyEquivalent.lowercased() == "n" && modifierMask(of: item) == .command
        }
            ?? fileMenu.items.first { $0.title == "New Window" }
            ?? fileMenu.items.first { $0.action == #selector(NSDocumentController.newDocument(_:)) }
        if let match {
            stockNewWindowAction = StockMenuAction(item: match)
        }
    }

    private func populateFileMenu(_ menu: NSMenu) {
        captureNewWindowAction(from: menu)
        menu.removeAllItems()

        add(
            "New Conversation",
            to: menu,
            keyEquivalent: "n",
            resolve: { [weak self] window -> (() -> Void)? in
                if let window { return { window.newConversation() } }
                return self?.stockNewWindowAction.map { action in { action.invoke() } }
            },
            action: { $0() }
        )
        add(
            "New Window",
            to: menu,
            keyEquivalent: "n",
            modifiers: [.shift, .command],
            resolve: { [weak self] _ in
                self?.stockNewWindowAction.map { action in { action.invoke() } }
            },
            action: { $0() }
        )
        menu.addItem(.separator())
        add("Open Conversation…", to: menu, keyEquivalent: "o") { [weak self] window in
            self?.performAsync(in: window) { await $0.openConversation() }
        }
        add("Continue Latest", to: menu) { [weak self] window in
            self?.performAsync(in: window) { await $0.continueLatest() }
        }
        add("Reveal Conversation File", to: menu, enabled: { $0.menuLibraryRow?.sessionFile != nil }) { window in
            if let row = window.menuLibraryRow { window.revealLibraryFile(row) }
        }
        menu.addItem(.separator())
        add("Export HTML…", to: menu, enabled: { $0.canInspectPi }) { [weak self] window in
            self?.performAsync(in: window) { await $0.exportHTML() }
        }
        add(
            "Export Conversation Data…",
            to: menu,
            enabled: { $0.canModifyBinding && $0.session.controls.sessionFile != nil }
        ) { [weak self] window in
            self?.performAsync(in: window) { await $0.exportActiveBranch() }
        }
        menu.addItem(.separator())
        let closeItem = NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        closeItem.keyEquivalentModifierMask = [.command]
        menu.addItem(closeItem)
    }

    private func populateEditMenu(_ menu: NSMenu) {
        clearConflictingEditShortcuts(in: menu)
        let insertionIndex = editInsertionIndex(in: menu)
        var items: [NSMenuItem] = []
        if insertionIndex > 0, !menu.items[insertionIndex - 1].isSeparatorItem {
            items.append(.separator())
        }
        items.append(contentsOf: [
            makeItem("Find in Conversation", keyEquivalent: "f") { $0.findInConversation() },
            makeItem(
                "Find Next",
                keyEquivalent: "g",
                enabled: { !$0.transcriptSearchQuery.isEmpty }
            ) { $0.transcriptNavigation = TranscriptNavigation(destination: .nextMatch) },
            makeItem(
                "Find Previous",
                keyEquivalent: "g",
                modifiers: [.shift, .command],
                enabled: { !$0.transcriptSearchQuery.isEmpty }
            ) { $0.transcriptNavigation = TranscriptNavigation(destination: .previousMatch) },
            makeItem("Search Conversations", keyEquivalent: "f", modifiers: [.shift, .command]) { $0.searchConversations() },
            .separator(),
            makeItem("Copy Selected Message", enabled: { $0.selectedTranscriptRow != nil }) { window in
                if let row = window.selectedTranscriptRow { copyToPasteboard(row.copyableText) }
            },
            makeItem(
                "Copy Last Reply",
                enabled: { $0.canInspectPi || !$0.session.transcript.authoritativeRows.isEmpty }
            ) { [weak self] window in
                self?.performAsync(in: window) { await $0.copyLastReply() }
            },
            .separator(),
            makeItem("Attach File…") { $0.attachFilesFromMenu() },
            makeItem("Insert Path…") { $0.insertPathRequest += 1 },
            makeItem("Paste Image") { _ = $0.pasteComposerImage() },
            makeRemoveAttachmentSubmenuItem(),
            makeItem("Edit Draft Externally…") { $0.presentation = .draftEditor }
        ])
        if insertionIndex < menu.numberOfItems, !menu.items[insertionIndex].isSeparatorItem {
            items.append(.separator())
        }
        for (offset, item) in items.enumerated() {
            menu.insertItem(item, at: insertionIndex + offset)
        }
    }

    private func editInsertionIndex(in menu: NSMenu) -> Int {
        if let selectAllIndex = menu.items.firstIndex(where: { $0.action == #selector(NSResponder.selectAll(_:)) }) {
            return selectAllIndex + 1
        }
        return menu.items.firstIndex(where: isTrailingSystemEditItem) ?? menu.numberOfItems
    }

    private func isTrailingSystemEditItem(_ item: NSMenuItem) -> Bool {
        item.title == "AutoFill"
            || item.submenu?.title == "AutoFill"
            || item.action == Selector(("startDictation:"))
            || item.title == "Start Dictation…"
            || item.title == "Start Dictation..."
            || item.action == #selector(NSApplication.orderFrontCharacterPalette(_:))
            || item.title == "Emoji & Symbols"
    }

    private func clearConflictingEditShortcuts(in menu: NSMenu) {
        for item in menu.items {
            if let submenu = item.submenu {
                clearConflictingEditShortcuts(in: submenu)
            }
            let key = item.keyEquivalent.lowercased()
            guard key == "f" || key == "g" else { continue }
            let mods = modifierMask(of: item)
            let isShiftCommand = mods == [.command, .shift]
                || (mods == .command && (item.keyEquivalent == "F" || item.keyEquivalent == "G"))
            if mods == .command || isShiftCommand {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
            }
        }
    }

    private func makeRemoveAttachmentSubmenuItem() -> NSMenuItem {
        let submenu = NSMenu(title: "Remove Attachment")
        submenu.delegate = self
        removeAttachmentMenu = submenu
        let item = makeItem(
            "Remove Attachment",
            resolve: { $0 },
            enabled: { !$0.session.attachments.isEmpty },
            action: { _ in }
        )
        item.submenu = submenu
        item.target = self
        item.action = #selector(performCommand(_:))
        return item
    }

    func populateRemoveAttachmentMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let window = conversation else { return }
        let session = window.session
        for attachment in session.attachments {
            let attachmentID = attachment.id
            add(
                attachment.displayName,
                to: menu,
                resolve: { [weak session] currentWindow -> SessionCoordinator? in
                    guard let session, currentWindow?.session === session else { return nil }
                    return session
                },
                action: { target in
                    target.removeAttachment(attachmentID)
                }
            )
        }
    }

    private func populateViewMenu(_ menu: NSMenu) {
        let insertionIndex = menu.items.firstIndex { item in
            item.action == #selector(NSWindow.toggleTabBar(_:))
                || item.action == #selector(NSWindow.toggleTabOverview(_:))
                || item.action == #selector(NSWindow.toggleFullScreen(_:))
                || item.title.contains("Tab Bar")
                || item.title.contains("Full Screen")
        } ?? menu.numberOfItems

        var items: [NSMenuItem] = [
            makeItem("Show/Hide Sidebar", keyEquivalent: "s", modifiers: [.control, .command]) { $0.toggleConversations() },
            makeItem("Show/Hide Inspector", keyEquivalent: "0", modifiers: [.option, .command]) { $0.toggleSessionInfo() },
            makeItem("Show Context Details") { $0.revealInspector(.context) },
            makeItem("Focus Composer") { $0.focusComposer() },
            .separator(),
            makeSubmenuItem(makeLibrarySubmenu()),
            makeSubmenuItem(makeTranscriptSubmenu())
        ]
        if insertionIndex < menu.numberOfItems, !menu.items[insertionIndex].isSeparatorItem {
            items.append(.separator())
        }
        for (offset, item) in items.enumerated() {
            menu.insertItem(item, at: insertionIndex + offset)
        }
    }

    private func makeLibrarySubmenu() -> NSMenu {
        let menu = NSMenu(title: "Library")
        for mode in ConversationGroupingMode.allCases {
            add(
                "Group by \(mode.displayName)",
                to: menu,
                checked: { $0.preferences.groupingMode == mode }
            ) { $0.setGroupingMode(mode) }
        }
        menu.addItem(.separator())
        add("Named Only", to: menu, checked: { $0.libraryNamedOnly }) { $0.libraryNamedOnly.toggle() }
        add("Current Directory", to: menu, checked: { $0.libraryCurrentDirectoryOnly }) { $0.libraryCurrentDirectoryOnly.toggle() }
        add("Show Missing Workspaces", to: menu, checked: { $0.libraryShowMissingWorkspaces }) { $0.libraryShowMissingWorkspaces.toggle() }

        let sortMenu = submenu("Sort Order", in: menu)
        for sort in LibrarySortOrder.allCases {
            add(
                sort.rawValue.capitalized,
                to: sortMenu,
                checked: { $0.librarySortOrder == sort }
            ) { $0.librarySortOrder = sort }
        }

        add("Search File Contents", to: menu, enabled: { !$0.conversationsSearchQuery.isEmpty }) { window in
            window.searchConversations()
            window.contentSearchRequest += 1
        }
        add("Expand Sections", to: menu) { $0.collapsedLibrarySections.removeAll() }
        add("Collapse Sections", to: menu) { window in
            window.collapsedLibrarySections = Set(window.librarySections.map(\.id))
        }
        add("Refresh History", to: menu) { window in
            if window.effectiveLayout.conversations == .collapsed { window.toggleConversations() }
            window.refreshLibrary()
        }
        return menu
    }

    private func makeTranscriptSubmenu() -> NSMenu {
        let menu = NSMenu(title: "Transcript")
        add("Jump to Latest", to: menu) { $0.transcriptNavigation = TranscriptNavigation(destination: .latest) }
        add("Previous Message", to: menu) { $0.transcriptNavigation = TranscriptNavigation(destination: .previousPrompt) }
        add("Next Message", to: menu) { $0.transcriptNavigation = TranscriptNavigation(destination: .nextPrompt) }
        add("Show Thinking", to: menu, checked: { $0.showThinking }) { $0.showThinking.toggle() }
        add("Expand Steps", to: menu) { $0.setAllToolResultsExpanded(true) }
        add("Collapse Steps", to: menu) { $0.setAllToolResultsExpanded(false) }
        add("Inspect Selected Output…", to: menu, enabled: { $0.selectedTranscriptRow != nil }) {
            $0.presentation = .transcriptOutput
        }
        return menu
    }

    private func populateHelpMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        add(
            "Keyboard Shortcuts…",
            to: menu,
            resolve: { [weak self] _ in self?.resolvedShortcutsOpener },
            action: { $0() }
        )
        addGlobal("Pi Help", to: menu) {
            if let url = URL(string: "https://github.com/earendil-works/pi") { openSafeHTTPS(url) }
        }
        add("Installed Release Notes", to: menu) { [weak self] window in
            self?.performAsync(in: window) { await $0.showReleaseNotes() }
        }
        add("Report a Bug…", to: menu) { window in
            let directory = window.session.controls.workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            window.presentHandoff(.bug, directory: directory)
        }
    }
}
