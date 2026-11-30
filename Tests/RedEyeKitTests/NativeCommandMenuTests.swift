import AppKit
import Testing
@testable import RedEyeKit

@MainActor
struct NativeCommandMenuTests {
    @Test func nativePinActsOnTheLibraryTargetInsteadOfTheDisplayedConversation() throws {
        let fixture = MenuFixture()
        let registry = passiveRegistry()
        let first = draft("First", registry: registry)
        let second = draft("Second", registry: registry)
        first.session.draftPinned = true
        second.session.draftPinned = true
        fixture.keyWindow = fixture.conversationWindow(for: first)
        let conversation = try submenu("Conversation", in: fixture.bar)
        conversation.update()
        let unpin = try #require(conversation.item(withTitle: "Unpin"))
        #expect(unpin.isEnabled)

        first.libraryTarget = .draft(second.activeDraftHandle)
        conversation.performActionForItem(at: conversation.index(of: unpin))
        #expect(first.session.draftPinned)
        #expect(!second.session.draftPinned)
        conversation.update()
        #expect(unpin.title == "Pin")
    }

    @Test func workspaceCommandUsesTheCurrentNativeWindowAndDropsDetachedOwners() throws {
        let fixture = MenuFixture()
        let registry = passiveRegistry()
        let first = draft("First", registry: registry)
        let second = draft("Second", registry: registry)
        let firstWindow = fixture.conversationWindow(for: first)
        let secondWindow = fixture.conversationWindow(for: second)
        fixture.keyWindow = firstWindow
        let workspace = try submenu("Workspace", in: fixture.bar)
        let git = try submenu("Git Commits", in: workspace)
        git.update()
        let showCommits = try #require(git.item(withTitle: "Show Recent Commits"))
        #expect(showCommits.isEnabled)

        fixture.keyWindow = secondWindow
        git.performActionForItem(at: git.index(of: showCommits))
        #expect(first.inspectorScrollTarget == nil)
        #expect(second.inspectorScrollTarget == .git)

        let revision = second.inspectorScrollRevision
        let registration = try #require(secondWindow.contentView?.subviews.first)
        registration.removeFromSuperview()
        let action = try #require(showCommits.action)
        #expect(NSApplication.shared.sendAction(action, to: showCommits.target, from: showCommits))
        #expect(second.inspectorScrollRevision == revision)
        git.update()
        #expect(!showCommits.isEnabled)
    }

    @Test func nonConversationFocusDisablesSessionActionsButStillRoutesToSettings() throws {
        let fixture = MenuFixture()
        let window = draft("Draft", registry: passiveRegistry())
        let conversationWindow = fixture.conversationWindow(for: window)
        fixture.keyWindow = conversationWindow
        let conversation = try submenu("Conversation", in: fixture.bar)
        conversation.update()
        let pin = try #require(conversation.item(withTitle: "Pin"))
        #expect(pin.isEnabled)

        let settingsWindow = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        fixture.keyWindow = settingsWindow
        let action = try #require(pin.action)
        #expect(NSApplication.shared.sendAction(action, to: pin.target, from: pin))
        #expect(!window.session.draftPinned)
        conversation.update()
        #expect(!pin.isEnabled)
        let models = try submenu("Model & Context", in: conversation)
        models.update()
        #expect(models.item(withTitle: "Cycle Model")?.isEnabled == false)
        #expect(models.item(withTitle: "Auto-Summarize Context")?.state == .off)

        let application = RedEyeApplicationState.shared
        let previousTab = application.settingsTab
        defer { application.settingsTab = previousTab }
        var openedTabs: [SettingsTab] = []
        fixture.menus.setSettingsOpener { openedTabs.append(application.settingsTab) }
        try dispatch("Manage Defaults & Scoped Models…", in: models)
        let pi = try submenu("Pi", in: fixture.bar)
        fixture.keyWindow = nil
        try dispatch("Models & Behavior Settings…", in: pi)
        try dispatch("Trust, Packages & Updates…", in: submenu("Advanced", in: pi))
        #expect(openedTabs == [.defaults, .defaults, .trust])
    }

    @Test func liveWorkerMenuShowsUnknownRetryAndTogglesWarmState() async throws {
        let fixture = MenuFixture()
        let directory = FileManager.default.temporaryDirectory
        let file = directory.appending(path: "\(UUID()).jsonl")
        let worker = ScriptedSessionWorker(generation: 9_000_003, file: file)
        let registry = SessionRegistry { _, _ in worker }
        let window = draft("Live", registry: registry)
        fixture.keyWindow = fixture.conversationWindow(for: window)
        let advanced = try submenu("Advanced", in: submenu("Pi", in: fixture.bar))
        let retry = try submenu("Auto-Retry on Error", in: advanced)
        let enable = try #require(retry.item(withTitle: "Enable"))
        let disable = try #require(retry.item(withTitle: "Disable"))
        let warm = try #require(advanced.item(withTitle: "Keep Session Warm"))
        window.session.resumeSavedSession(sessionFile: file, workingDirectory: directory)
        await window.session.waitForLaunch()

        let application = RedEyeApplicationState.shared
        defer { application.autoRetryByGeneration[worker.generation] = nil }
        retry.update()
        #expect(enable.isEnabled && disable.isEnabled)
        #expect(enable.state == .off && disable.state == .off)
        application.recordAutoRetry(false, for: worker.generation)
        retry.update()
        #expect(enable.state == .off && disable.state == .on)

        advanced.update()
        #expect(warm.isEnabled && warm.state == .off)
        advanced.performActionForItem(at: advanced.index(of: warm))
        #expect(window.session.keepLive)
        advanced.update()
        #expect(warm.state == .on)
        fixture.keyWindow = nil
        advanced.update()
        retry.update()
        #expect(!warm.isEnabled && warm.state == .off)
        #expect(!disable.isEnabled && disable.state == .off)
        await registry.shutdownAllWorkers()
    }

    @Test func standardMenusInstallExactOrderShortcutsAndPreserveStockItems() throws {
        let fixture = StandardMenuFixture()
        let titles = fixture.bar.items.compactMap { $0.submenu?.title }
        #expect(titles == [
            "Red Eye", "File", "Edit", "View", "Conversation", "Workspace", "Pi", "Window Fixture", "Help"
        ])

        let file = try submenu("File", in: fixture.bar)
        #expect(file.items.map { $0.isSeparatorItem ? "-" : $0.title } == [
            "New Conversation",
            "New Window",
            "-",
            "Open Conversation…",
            "Continue Latest",
            "Reveal Conversation File",
            "-",
            "Export HTML…",
            "Export Conversation Data…",
            "-",
            "Close Window"
        ])
        #expect(file.items.filter { $0.keyEquivalent.lowercased() == "w" }.count == 1)
        try expectShortcut(try #require(file.item(withTitle: "New Conversation")), key: "n", modifiers: [.command])
        try expectShortcut(try #require(file.item(withTitle: "New Window")), key: "n", modifiers: [.shift, .command])
        try expectShortcut(try #require(file.item(withTitle: "Open Conversation…")), key: "o", modifiers: [.command])
        let close = try #require(file.item(withTitle: "Close Window"))
        try expectShortcut(close, key: "w", modifiers: [.command])
        #expect(close.action == #selector(NSWindow.performClose(_:)))
        #expect(close.target == nil)

        let edit = try submenu("Edit", in: fixture.bar)
        #expect(edit.item(withTitle: "Undo") != nil)
        #expect(edit.item(withTitle: "Paste") != nil)
        let stockFind = try submenu("Find", in: edit)
        #expect(stockFind.item(withTitle: "Find…")?.keyEquivalent == "")
        #expect(stockFind.item(withTitle: "Find Next")?.keyEquivalent == "")
        #expect(stockFind.item(withTitle: "Find Previous")?.keyEquivalent == "")
        #expect(stockFind.item(withTitle: "Find in Workspace")?.keyEquivalent == "")
        try expectShortcut(try #require(stockFind.item(withTitle: "Find and Replace…")), key: "f", modifiers: [.option, .command])
        try expectShortcut(try #require(edit.item(withTitle: "Find in Conversation")), key: "f", modifiers: [.command])
        try expectShortcut(try #require(edit.item(withTitle: "Find Next")), key: "g", modifiers: [.command])
        try expectShortcut(try #require(edit.item(withTitle: "Find Previous")), key: "g", modifiers: [.shift, .command])
        try expectShortcut(try #require(edit.item(withTitle: "Search Conversations")), key: "f", modifiers: [.shift, .command])
        #expect(edit.item(withTitle: "Remove Attachment")?.submenu != nil)
        #expect(edit.item(withTitle: "Edit Draft Externally…") != nil)

        let view = try submenu("View", in: fixture.bar)
        #expect(view.items.map { $0.isSeparatorItem ? "-" : $0.title } == [
            "Show/Hide Sidebar",
            "Show/Hide Inspector",
            "Show Context Details",
            "Focus Composer",
            "-",
            "Library",
            "Transcript",
            "-",
            "Show Tab Bar",
            "Enter Full Screen"
        ])
        try expectShortcut(try #require(view.item(withTitle: "Show/Hide Sidebar")), key: "s", modifiers: [.control, .command])
        try expectShortcut(try #require(view.item(withTitle: "Show/Hide Inspector")), key: "0", modifiers: [.option, .command])

        let help = try submenu("Help", in: fixture.bar)
        #expect(help === fixture.helpMenu)
        #expect(help.items.map(\.title) == [
            "Keyboard Shortcuts…",
            "Pi Help",
            "Installed Release Notes",
            "Report a Bug…"
        ])
    }

    @Test func standardMenuDiscoveryFallsBackAcrossLocalizedTitlesUsingSelectors() throws {
        let fixture = StandardMenuFixture(localizedTitles: true)
        let titles = fixture.bar.items.compactMap { $0.submenu?.title }
        #expect(titles == [
            "AppMenu", "Datei", "Bearbeiten", "Darstellung", "Conversation", "Workspace", "Pi", "Fenster", "Hilfe"
        ])

        let file = try submenu("Datei", in: fixture.bar)
        #expect(file.item(withTitle: "New Conversation") != nil)
        let edit = try submenu("Bearbeiten", in: fixture.bar)
        #expect(edit.item(withTitle: "Find in Conversation") != nil)
        let view = try submenu("Darstellung", in: fixture.bar)
        #expect(view.item(withTitle: "Show/Hide Sidebar") != nil)
        let help = try submenu("Hilfe", in: fixture.bar)
        #expect(help.item(withTitle: "Keyboard Shortcuts…") != nil)
    }

    @Test func zeroWindowFallbacksRouteNewWindowSettingsAndKeyboardShortcuts() throws {
        let fixture = StandardMenuFixture()
        let file = try submenu("File", in: fixture.bar)
        let edit = try submenu("Edit", in: fixture.bar)
        let view = try submenu("View", in: fixture.bar)
        let help = try submenu("Help", in: fixture.bar)
        let pi = try submenu("Pi", in: fixture.bar)

        fixture.keyWindow = nil
        file.update()
        edit.update()
        view.update()
        help.update()

        #expect(file.item(withTitle: "New Conversation")?.isEnabled == true)
        #expect(file.item(withTitle: "New Window")?.isEnabled == true)
        #expect(file.item(withTitle: "Open Conversation…")?.isEnabled == false)
        #expect(file.item(withTitle: "Reveal Conversation File")?.isEnabled == false)
        #expect(edit.item(withTitle: "Find in Conversation")?.isEnabled == false)
        #expect(edit.item(withTitle: "Remove Attachment")?.isEnabled == false)
        #expect(view.item(withTitle: "Show/Hide Sidebar")?.isEnabled == false)
        #expect(help.item(withTitle: "Keyboard Shortcuts…")?.isEnabled == true)
        #expect(help.item(withTitle: "Pi Help")?.isEnabled == true)
        #expect(help.item(withTitle: "Installed Release Notes")?.isEnabled == false)
        #expect(help.item(withTitle: "Report a Bug…")?.isEnabled == false)

        try dispatch("New Conversation", in: file)
        try dispatch("New Window", in: file)
        #expect(fixture.stockNewWindowCalls == 2)
        #expect(fixture.stockNewWindowSenders.allSatisfy { $0 === fixture.stockNewWindowItem })

        let application = RedEyeApplicationState.shared
        let previousTab = application.settingsTab
        defer { application.settingsTab = previousTab }
        try dispatch("Models & Behavior Settings…", in: pi)
        #expect(fixture.stockSettingsCalls == 1)
        #expect(application.settingsTab == .defaults)

        var overrideCalls = 0
        fixture.menus.setSettingsOpener { overrideCalls += 1 }
        try dispatch("Models & Behavior Settings…", in: pi)
        #expect(overrideCalls == 1)
        #expect(fixture.stockSettingsCalls == 1)

        var shortcutsOpened = 0
        fixture.menus.setShortcutsOpener { shortcutsOpened += 1 }
        try dispatch("Keyboard Shortcuts…", in: help)
        #expect(shortcutsOpened == 1)

        let window = draft("Existing draft", registry: passiveRegistry())
        fixture.keyWindow = fixture.conversationWindow(for: window)
        let initialDraftCount = window.drafts.count
        try dispatch("New Conversation", in: file)
        #expect(window.drafts.count == initialDraftCount + 1)
        #expect(fixture.stockNewWindowCalls == 2)
        try dispatch("New Window", in: file)
        #expect(fixture.stockNewWindowCalls == 3)
    }

    @Test func nonConversationWindowDisablesStandardSessionItemsAndEnablesHelpGlobalItems() throws {
        let fixture = StandardMenuFixture()
        let nonConversation = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        fixture.keyWindow = nonConversation

        let file = try submenu("File", in: fixture.bar)
        let edit = try submenu("Edit", in: fixture.bar)
        let view = try submenu("View", in: fixture.bar)
        let help = try submenu("Help", in: fixture.bar)
        let library = try submenu("Library", in: view)
        let transcript = try submenu("Transcript", in: view)

        file.update()
        edit.update()
        view.update()
        help.update()
        library.update()
        transcript.update()

        #expect(file.item(withTitle: "Open Conversation…")?.isEnabled == false)
        #expect(file.item(withTitle: "Continue Latest")?.isEnabled == false)
        #expect(file.item(withTitle: "Export HTML…")?.isEnabled == false)
        #expect(file.item(withTitle: "Export Conversation Data…")?.isEnabled == false)
        #expect(edit.item(withTitle: "Find Next")?.isEnabled == false)
        #expect(edit.item(withTitle: "Copy Last Reply")?.isEnabled == false)
        #expect(edit.item(withTitle: "Remove Attachment")?.isEnabled == false)
        #expect(library.item(withTitle: "Named Only")?.isEnabled == false)
        #expect(library.item(withTitle: "Named Only")?.state == .off)
        #expect(transcript.item(withTitle: "Show Thinking")?.isEnabled == false)
        #expect(transcript.item(withTitle: "Show Thinking")?.state == .off)
        #expect(help.item(withTitle: "Keyboard Shortcuts…")?.isEnabled == true)
        #expect(help.item(withTitle: "Pi Help")?.isEnabled == true)
        #expect(help.item(withTitle: "Installed Release Notes")?.isEnabled == false)
        #expect(help.item(withTitle: "Report a Bug…")?.isEnabled == false)
    }

    @Test func removeAttachmentSubmenuPopulatesDynamicallyAndGuardsStaleSessions() throws {
        let fixture = StandardMenuFixture()
        let registry = passiveRegistry()
        let first = draft("First", registry: registry)
        let second = draft("Second", registry: registry)
        let firstAttachment = ComposerAttachment.pathReference(URL(fileURLWithPath: "/tmp/one.txt"), displayPath: "one.txt")
        let secondAttachment = ComposerAttachment.textFile(URL(fileURLWithPath: "/tmp/two.swift"), content: "let a = 1", byteCount: 9)
        try first.session.addAttachment(firstAttachment)
        try first.session.addAttachment(secondAttachment)

        let firstWindow = fixture.conversationWindow(for: first)
        let secondWindow = fixture.conversationWindow(for: second)
        fixture.keyWindow = firstWindow

        let edit = try submenu("Edit", in: fixture.bar)
        let removeItem = try #require(edit.item(withTitle: "Remove Attachment"))
        let removeMenu = try #require(removeItem.submenu)

        edit.update()
        #expect(removeItem.isEnabled)
        fixture.menus.menuNeedsUpdate(removeMenu)
        #expect(removeMenu.items.map(\.title) == ["one.txt", "two.swift"])

        fixture.keyWindow = secondWindow
        let firstMenuItem = try #require(removeMenu.item(withTitle: "one.txt"))
        let firstMenuAction = try #require(firstMenuItem.action)
        #expect(NSApplication.shared.sendAction(firstMenuAction, to: firstMenuItem.target, from: firstMenuItem))
        #expect(first.session.attachments.count == 2)

        fixture.keyWindow = firstWindow
        #expect(NSApplication.shared.sendAction(firstMenuAction, to: firstMenuItem.target, from: firstMenuItem))
        #expect(first.session.attachments == [secondAttachment])

        fixture.menus.menuNeedsUpdate(removeMenu)
        #expect(removeMenu.items.map(\.title) == ["two.swift"])
        try dispatch("two.swift", in: removeMenu)
        #expect(first.session.attachments.isEmpty)

        edit.update()
        #expect(!removeItem.isEnabled)
        fixture.menus.menuNeedsUpdate(removeMenu)
        #expect(removeMenu.items.isEmpty)
    }

    @Test func viewAndEditMenusValidateAndMutateWindowStateWithoutStartingPi() throws {
        let fixture = StandardMenuFixture()
        let window = draft("Draft", registry: passiveRegistry())
        fixture.keyWindow = fixture.conversationWindow(for: window)

        let edit = try submenu("Edit", in: fixture.bar)
        edit.update()
        #expect(edit.item(withTitle: "Find Next")?.isEnabled == false)
        #expect(edit.item(withTitle: "Find Previous")?.isEnabled == false)
        #expect(edit.item(withTitle: "Copy Selected Message")?.isEnabled == false)
        #expect(edit.item(withTitle: "Copy Last Reply")?.isEnabled == false)

        window.transcriptSearchQuery = "timeout"
        try dispatch("Find Next", in: edit)
        #expect(window.transcriptNavigation?.destination == .nextMatch)
        try dispatch("Find Previous", in: edit)
        #expect(window.transcriptNavigation?.destination == .previousMatch)
        try dispatch("Find in Conversation", in: edit)
        #expect(window.isTranscriptSearchPresented)
        #expect(window.findRequest == 1)
        try dispatch("Insert Path…", in: edit)
        #expect(window.insertPathRequest == 1)
        try dispatch("Edit Draft Externally…", in: edit)
        #expect(window.presentation == .draftEditor)

        let view = try submenu("View", in: fixture.bar)
        let library = try submenu("Library", in: view)
        let sort = try submenu("Sort Order", in: library)
        let transcript = try submenu("Transcript", in: view)

        let initialSidebarVisible = window.effectiveLayout.conversations != .collapsed
        try dispatch("Show/Hide Sidebar", in: view)
        #expect((window.effectiveLayout.conversations != .collapsed) != initialSidebarVisible)
        let initialInspectorVisible = window.effectiveLayout.sessionInfo != .collapsed
        try dispatch("Show/Hide Inspector", in: view)
        #expect((window.effectiveLayout.sessionInfo != .collapsed) != initialInspectorVisible)
        try dispatch("Show Context Details", in: view)
        #expect(window.inspectorScrollTarget == .context)
        let focusBefore = window.focusRequestCounter
        try dispatch("Focus Composer", in: view)
        #expect(window.focusTarget == .composer)
        #expect(window.focusRequestCounter == focusBefore + 1)

        library.update()
        sort.update()
        #expect(library.item(withTitle: "Group by Day")?.state == .on)
        #expect(sort.item(withTitle: "Recent")?.state == .on)
        #expect(library.item(withTitle: "Search File Contents")?.isEnabled == false)

        try dispatch("Group by Status", in: library)
        library.update()
        #expect(window.preferences.groupingMode == .status)
        #expect(library.item(withTitle: "Group by Status")?.state == .on)
        #expect(library.item(withTitle: "Group by Day")?.state == .off)

        try dispatch("Named Only", in: library)
        try dispatch("Current Directory", in: library)
        try dispatch("Show Missing Workspaces", in: library)
        try dispatch("Thread", in: sort)
        library.update()
        sort.update()
        #expect(window.libraryNamedOnly)
        #expect(window.libraryCurrentDirectoryOnly)
        #expect(window.libraryShowMissingWorkspaces)
        #expect(library.item(withTitle: "Named Only")?.state == .on)
        #expect(sort.item(withTitle: "Thread")?.state == .on)

        window.conversationsSearchQuery = "auth"
        try dispatch("Search File Contents", in: library)
        #expect(window.contentSearchRequest == 1)

        transcript.update()
        #expect(transcript.item(withTitle: "Show Thinking")?.state == .on)
        #expect(transcript.item(withTitle: "Inspect Selected Output…")?.isEnabled == false)
        try dispatch("Show Thinking", in: transcript)
        transcript.update()
        #expect(!window.showThinking)
        #expect(transcript.item(withTitle: "Show Thinking")?.state == .off)
        try dispatch("Jump to Latest", in: transcript)
        #expect(window.transcriptNavigation?.destination == .latest)
        try dispatch("Previous Message", in: transcript)
        #expect(window.transcriptNavigation?.destination == .previousPrompt)
        try dispatch("Next Message", in: transcript)
        #expect(window.transcriptNavigation?.destination == .nextPrompt)
    }

    @Test func fileExportsAndReportBugValidateAgainstSessionState() async throws {
        let fixture = StandardMenuFixture()
        let directory = FileManager.default.temporaryDirectory
        let file = directory.appending(path: "\(UUID()).jsonl")
        let worker = ScriptedSessionWorker(generation: 9_000_004, file: file)
        let registry = SessionRegistry { _, _ in worker }
        let window = draft("Live", registry: registry)
        fixture.keyWindow = fixture.conversationWindow(for: window)

        let menuFile = try submenu("File", in: fixture.bar)
        let help = try submenu("Help", in: fixture.bar)
        menuFile.update()
        help.update()
        #expect(menuFile.item(withTitle: "Export HTML…")?.isEnabled == false)
        #expect(menuFile.item(withTitle: "Export Conversation Data…")?.isEnabled == false)
        #expect(help.item(withTitle: "Installed Release Notes")?.isEnabled == true)
        #expect(help.item(withTitle: "Report a Bug…")?.isEnabled == true)

        window.session.resumeSavedSession(sessionFile: file, workingDirectory: directory)
        await window.session.waitForLaunch()
        for _ in 0..<200 where !window.canModifyBinding {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(window.canModifyBinding)
        menuFile.update()
        #expect(menuFile.item(withTitle: "Export HTML…")?.isEnabled == true)
        #expect(menuFile.item(withTitle: "Export Conversation Data…")?.isEnabled == true)

        try dispatch("Report a Bug…", in: help)
        #expect(window.presentation == .handoff)
        #expect(window.handoff?.plan.operation == .bug)
        await registry.shutdownAllWorkers()
    }

    @Test func keyboardShortcutsWindowControllerCreatesSingleReusableWindowOnDemand() {
        let controller = KeyboardShortcutsWindowController()
        #expect(controller.window == nil)
        let first = controller.ensureWindow()
        let second = controller.ensureWindow()
        #expect(first === second)
        #expect(first.title == "Keyboard Shortcuts")
        #expect(first.contentLayoutRect.size == NSSize(width: 650, height: 490))
        #expect(first.isReleasedWhenClosed == false)
        let expectedStyle: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        #expect(first.styleMask.contains(expectedStyle))
        #expect(first.contentViewController != nil)
    }

    @Test func settingsWindowControllerCreatesSingleReusableDeferredWindowOnDemand() {
        let controller = SettingsWindowController()
        #expect(controller.window == nil)
        let first = controller.ensureWindow(application: .shared)
        let second = controller.ensureWindow(application: .shared)
        #expect(first === second)
        #expect(first.title == "Settings")
        #expect(first.contentLayoutRect.size == NSSize(width: 680, height: 500))
        #expect(first.isReleasedWhenClosed == false)
        let expectedStyle: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        #expect(first.styleMask.contains(expectedStyle))
        #expect(!first.styleMask.contains(.resizable))
        #expect(first.contentViewController != nil)
    }

    @Test func appMenuInstallsSettingsAfterAboutAndRoutesZeroWindowSettingsCommands() throws {
        _ = NSApplication.shared
        let bar = NSMenu()
        let menus = NativeCommandMenus(application: .shared, keyWindow: { nil })

        let appMenu = NSMenu(title: "Red Eye")
        appMenu.addItem(NSMenuItem(
            title: "About Red Eye",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        ))
        appMenu.addItem(.separator())
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = NSMenu(title: "Services")
        appMenu.addItem(servicesItem)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(
            title: "Hide Red Eye",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        ))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(
            title: "Quit Red Eye",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        ))
        addSubmenu(appMenu, to: bar)

        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        addSubmenu(fileMenu, to: bar)

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        addSubmenu(editMenu, to: bar)

        let viewMenu = NSMenu(title: "View")
        addSubmenu(viewMenu, to: bar)

        let windowsMenu = NSMenu(title: "Window")
        addSubmenu(windowsMenu, to: bar)

        let helpMenu = NSMenu(title: "Help")
        addSubmenu(helpMenu, to: bar)

        menus.install(in: bar, before: windowsMenu, helpMenu: helpMenu)

        #expect(menus.stockSettingsAction == nil)
        #expect(appMenu.items.map { $0.isSeparatorItem ? "-" : $0.title } == [
            "About Red Eye",
            "-",
            "Settings…",
            "-",
            "Services",
            "-",
            "Hide Red Eye",
            "-",
            "Quit Red Eye"
        ])
        #expect(!hasAdjacentSeparators(appMenu))

        let settingsItem = try #require(appMenu.item(withTitle: "Settings…"))
        try expectShortcut(settingsItem, key: ",", modifiers: [.command])
        appMenu.update()
        #expect(settingsItem.isEnabled)

        let application = RedEyeApplicationState.shared
        let previousTab = application.settingsTab
        defer { application.settingsTab = previousTab }

        var openedTabs: [SettingsTab] = []
        menus.setSettingsOpener { openedTabs.append(application.settingsTab) }

        application.settingsTab = .general
        try dispatch("Settings…", in: appMenu)
        let pi = try submenu("Pi", in: bar)
        try dispatch("Models & Behavior Settings…", in: pi)
        let advanced = try submenu("Advanced", in: pi)
        try dispatch("Trust, Packages & Updates…", in: advanced)
        #expect(openedTabs == [.general, .defaults, .trust])

        let compactBar = NSMenu()
        let compactMenus = NativeCommandMenus(application: .shared, keyWindow: { nil })
        let compactAppMenu = NSMenu(title: "Red Eye")
        compactAppMenu.addItem(NSMenuItem(
            title: "About Red Eye",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        ))
        compactAppMenu.addItem(NSMenuItem(
            title: "Quit Red Eye",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        ))
        addSubmenu(compactAppMenu, to: compactBar)
        let compactWindows = NSMenu(title: "Window")
        addSubmenu(compactWindows, to: compactBar)
        compactMenus.install(in: compactBar, before: compactWindows)
        #expect(compactAppMenu.items.map { $0.isSeparatorItem ? "-" : $0.title } == [
            "About Red Eye",
            "-",
            "Settings…",
            "-",
            "Quit Red Eye"
        ])
        #expect(!hasAdjacentSeparators(compactAppMenu))
    }

    @Test func stockMenuActionRetainsTargetAfterOriginalFileItemRemoval() throws {
        @MainActor
        final class LocalStockTarget: NSObject {
            var newWindowCalls = 0

            @objc func openNewWindow(_ sender: AnyObject?) {
                newWindowCalls += 1
            }
        }

        _ = NSApplication.shared
        let bar = NSMenu()
        let menus = NativeCommandMenus(application: .shared, keyWindow: { nil })
        let windowsMenu = NSMenu(title: "Window")

        @MainActor
        func installWithEphemeralTarget() -> LocalStockTarget? {
            let target = LocalStockTarget()
            let appMenu = NSMenu(title: "Red Eye")
            appMenu.addItem(NSMenuItem(title: "Quit Red Eye", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
            addSubmenu(appMenu, to: bar)

            let fileMenu = NSMenu(title: "File")
            let newWindowItem = NSMenuItem(title: "New Window", action: #selector(LocalStockTarget.openNewWindow(_:)), keyEquivalent: "n")
            newWindowItem.target = target
            fileMenu.addItem(newWindowItem)
            addSubmenu(fileMenu, to: bar)

            addSubmenu(windowsMenu, to: bar)
            menus.install(in: bar, before: windowsMenu)
            #expect(!fileMenu.items.contains { $0 === newWindowItem })
            return target
        }

        weak var weakTarget: LocalStockTarget?
        autoreleasepool {
            weakTarget = installWithEphemeralTarget()
        }

        let retainedTarget = try #require(weakTarget)
        let file = try submenu("File", in: bar)
        try dispatch("New Window", in: file)
        #expect(retainedTarget.newWindowCalls == 1)
    }

    @Test func editMenuInsertsRedEyeCommandsInHIGPositionWithoutAdjacentSeparators() throws {
        let withSelectAll = makeEditMenuFixture(items: [
            NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a"),
            .separator(),
            NSMenuItem(title: "Start Dictation…", action: Selector(("startDictation:")), keyEquivalent: ""),
            NSMenuItem(title: "Emoji & Symbols", action: #selector(NSApplication.orderFrontCharacterPalette(_:)), keyEquivalent: "")
        ])
        let editWithSelectAll = try submenu("Edit", in: withSelectAll.bar)
        let titlesWithSelectAll = editWithSelectAll.items.map { $0.isSeparatorItem ? "-" : $0.title }
        #expect(titlesWithSelectAll == [
            "Undo",
            "Copy",
            "Paste",
            "Select All",
            "-",
            "Find in Conversation",
            "Find Next",
            "Find Previous",
            "Search Conversations",
            "-",
            "Copy Selected Message",
            "Copy Last Reply",
            "-",
            "Attach File…",
            "Insert Path…",
            "Paste Image",
            "Remove Attachment",
            "Edit Draft Externally…",
            "-",
            "Start Dictation…",
            "Emoji & Symbols"
        ])
        #expect(!hasAdjacentSeparators(editWithSelectAll))

        let withoutSelectAll = makeEditMenuFixture(items: [
            NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            .separator(),
            NSMenuItem(title: "AutoFill", action: nil, keyEquivalent: ""),
            NSMenuItem(title: "Start Dictation…", action: Selector(("startDictation:")), keyEquivalent: ""),
            NSMenuItem(title: "Emoji & Symbols", action: #selector(NSApplication.orderFrontCharacterPalette(_:)), keyEquivalent: "")
        ])
        let editWithoutSelectAll = try submenu("Edit", in: withoutSelectAll.bar)
        let titlesWithoutSelectAll = editWithoutSelectAll.items.map { $0.isSeparatorItem ? "-" : $0.title }
        #expect(titlesWithoutSelectAll == [
            "Undo",
            "Paste",
            "-",
            "Find in Conversation",
            "Find Next",
            "Find Previous",
            "Search Conversations",
            "-",
            "Copy Selected Message",
            "Copy Last Reply",
            "-",
            "Attach File…",
            "Insert Path…",
            "Paste Image",
            "Remove Attachment",
            "Edit Draft Externally…",
            "-",
            "AutoFill",
            "Start Dictation…",
            "Emoji & Symbols"
        ])
        #expect(!hasAdjacentSeparators(editWithoutSelectAll))
    }

    @Test func emptyLocalizedViewMenuBetweenEditAndWindowIsDiscoveredAndPopulated() throws {
        _ = NSApplication.shared
        let bar = NSMenu()
        let menus = NativeCommandMenus(application: .shared, keyWindow: { nil })

        let appMenu = NSMenu(title: "AppMenu")
        appMenu.addItem(NSMenuItem(title: "Beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        addSubmenu(appMenu, to: bar)

        let fileMenu = NSMenu(title: "Datei")
        fileMenu.addItem(NSMenuItem(title: "Schließen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        addSubmenu(fileMenu, to: bar)

        let editMenu = NSMenu(title: "Bearbeiten")
        editMenu.addItem(NSMenuItem(title: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        addSubmenu(editMenu, to: bar)

        let emptyViewMenu = NSMenu(title: "Darstellung")
        addSubmenu(emptyViewMenu, to: bar)

        let windowsMenu = NSMenu(title: "Fenster")
        addSubmenu(windowsMenu, to: bar)

        let helpMenu = NSMenu(title: "Hilfe")
        addSubmenu(helpMenu, to: bar)

        menus.install(in: bar, before: windowsMenu, helpMenu: helpMenu)

        let view = try submenu("Darstellung", in: bar)
        #expect(view.items.map { $0.isSeparatorItem ? "-" : $0.title } == [
            "Show/Hide Sidebar",
            "Show/Hide Inspector",
            "Show Context Details",
            "Focus Composer",
            "-",
            "Library",
            "Transcript"
        ])
    }

    private func makeEditMenuFixture(items: [NSMenuItem]) -> (bar: NSMenu, menus: NativeCommandMenus) {
        _ = NSApplication.shared
        let bar = NSMenu()
        let menus = NativeCommandMenus(application: .shared, keyWindow: { nil })

        let editMenu = NSMenu(title: "Edit")
        for item in items { editMenu.addItem(item) }
        addSubmenu(editMenu, to: bar)

        let windowsMenu = NSMenu(title: "Window")
        addSubmenu(windowsMenu, to: bar)

        menus.install(in: bar, before: windowsMenu)
        return (bar, menus)
    }

    private func hasAdjacentSeparators(_ menu: NSMenu) -> Bool {
        zip(menu.items, menu.items.dropFirst()).contains { $0.isSeparatorItem && $1.isSeparatorItem }
    }

    private func addSubmenu(_ menu: NSMenu, to parent: NSMenu) {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        parent.addItem(item)
    }

    private func expectShortcut(_ item: NSMenuItem, key: String, modifiers: NSEvent.ModifierFlags) throws {
        #expect(item.keyEquivalent == key)
        #expect(item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == modifiers)
    }

    private func passiveRegistry() -> SessionRegistry {
        SessionRegistry { _, _ in
            Issue.record("A passive menu action started Pi")
            throw CancellationError()
        }
    }

    private func draft(_ text: String, registry: SessionRegistry) -> WindowState {
        WindowState(draftText: text, preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
    }

    private func submenu(_ title: String, in menu: NSMenu) throws -> NSMenu {
        try #require(menu.item(withTitle: title)?.submenu)
    }

    private func dispatch(_ title: String, in menu: NSMenu) throws {
        menu.update()
        let item = try #require(menu.item(withTitle: title))
        #expect(item.isEnabled)
        let action = try #require(item.action)
        #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
    }
}

@MainActor
private final class MenuFixture {
    let bar = NSMenu()
    private let focus = Focus()
    let menus: NativeCommandMenus

    var keyWindow: NSWindow? {
        get { focus.window }
        set { focus.window = newValue }
    }

    init() {
        _ = NSApplication.shared
        menus = NativeCommandMenus(application: .shared, keyWindow: { [focus] in focus.window })
        let windowsMenu = NSMenu(title: "Window Fixture")
        let windowsItem = NSMenuItem()
        windowsItem.submenu = windowsMenu
        bar.addItem(windowsItem)
        menus.install(in: bar, before: windowsMenu)
    }

    func conversationWindow(for state: WindowState) -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let registration = ConversationMenuRegistrationView(menus: menus, state: state)
        window.contentView?.addSubview(registration)
        return window
    }

    private final class Focus {
        var window: NSWindow?
    }
}

@MainActor
private final class StandardMenuFixture {
    let bar = NSMenu()
    private let focus = Focus()
    private let stockTarget = StockTarget()
    let menus: NativeCommandMenus
    let helpMenu: NSMenu
    let stockNewWindowItem: NSMenuItem

    var keyWindow: NSWindow? {
        get { focus.window }
        set { focus.window = newValue }
    }

    var stockNewWindowCalls: Int { stockTarget.newWindowCalls }
    var stockNewWindowSenders: [AnyObject] { stockTarget.newWindowSenders }
    var stockSettingsCalls: Int { stockTarget.settingsCalls }

    init(localizedTitles: Bool = false) {
        _ = NSApplication.shared
        menus = NativeCommandMenus(application: .shared, keyWindow: { [focus] in focus.window })

        let appMenu = NSMenu(title: localizedTitles ? "AppMenu" : "Red Eye")
        let settingsItem = NSMenuItem(
            title: localizedTitles ? "Einstellungen…" : "Settings…",
            action: #selector(StockTarget.openSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = stockTarget
        appMenu.addItem(settingsItem)
        appMenu.addItem(NSMenuItem(
            title: localizedTitles ? "Beenden" : "Quit Red Eye",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        ))
        Self.addSubmenu(appMenu, to: bar)

        let fileMenu = NSMenu(title: localizedTitles ? "Datei" : "File")
        let newWindowItem = NSMenuItem(
            title: localizedTitles ? "Neues Fenster" : "New Window",
            action: #selector(StockTarget.openNewWindow(_:)),
            keyEquivalent: "n"
        )
        newWindowItem.target = stockTarget
        self.stockNewWindowItem = newWindowItem
        fileMenu.addItem(newWindowItem)
        fileMenu.addItem(NSMenuItem(
            title: localizedTitles ? "Schließen" : "Close",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        ))
        Self.addSubmenu(fileMenu, to: bar)

        let editMenu = NSMenu(title: localizedTitles ? "Bearbeiten" : "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        let findMenu = NSMenu(title: "Find")
        findMenu.addItem(NSMenuItem(title: "Find…", action: nil, keyEquivalent: "f"))
        findMenu.addItem(NSMenuItem(title: "Find Next", action: nil, keyEquivalent: "g"))
        let findPrevious = NSMenuItem(title: "Find Previous", action: nil, keyEquivalent: "g")
        findPrevious.keyEquivalentModifierMask = [.shift, .command]
        findMenu.addItem(findPrevious)
        findMenu.addItem(NSMenuItem(title: "Find in Workspace", action: nil, keyEquivalent: "F"))
        let findAndReplace = NSMenuItem(title: "Find and Replace…", action: nil, keyEquivalent: "f")
        findAndReplace.keyEquivalentModifierMask = [.option, .command]
        findMenu.addItem(findAndReplace)
        Self.addSubmenu(findMenu, to: editMenu)
        Self.addSubmenu(editMenu, to: bar)

        let viewMenu = NSMenu(title: localizedTitles ? "Darstellung" : "View")
        viewMenu.addItem(NSMenuItem(title: "Show Tab Bar", action: #selector(NSWindow.toggleTabBar(_:)), keyEquivalent: ""))
        viewMenu.addItem(NSMenuItem(title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f"))
        Self.addSubmenu(viewMenu, to: bar)

        let windowsMenu = NSMenu(title: localizedTitles ? "Fenster" : "Window Fixture")
        Self.addSubmenu(windowsMenu, to: bar)

        let helpMenu = NSMenu(title: localizedTitles ? "Hilfe" : "Help")
        helpMenu.addItem(NSMenuItem(title: "Red Eye Help", action: nil, keyEquivalent: "?"))
        Self.addSubmenu(helpMenu, to: bar)
        self.helpMenu = helpMenu

        menus.install(in: bar, before: windowsMenu, helpMenu: helpMenu)
    }

    func conversationWindow(for state: WindowState) -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let registration = ConversationMenuRegistrationView(menus: menus, state: state)
        window.contentView?.addSubview(registration)
        return window
    }

    private static func addSubmenu(_ menu: NSMenu, to parent: NSMenu) {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        parent.addItem(item)
    }

    private final class Focus {
        var window: NSWindow?
    }

    @MainActor
    private final class StockTarget: NSObject {
        var newWindowCalls = 0
        var newWindowSenders: [AnyObject] = []
        var settingsCalls = 0

        @objc func openNewWindow(_ sender: AnyObject?) {
            newWindowCalls += 1
            if let sender { newWindowSenders.append(sender) }
        }

        @objc func openSettings(_ sender: AnyObject?) {
            settingsCalls += 1
        }
    }
}
