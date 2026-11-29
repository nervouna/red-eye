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
        menu.performActionForItem(at: menu.index(of: item))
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
