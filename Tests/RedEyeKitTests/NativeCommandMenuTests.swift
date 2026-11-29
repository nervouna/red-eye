import AppKit
import SwiftUI
import Testing
@testable import RedEyeKit

@MainActor
struct NativeCommandMenuTests {
    @Test func nativePinActsOnTheLibraryTargetInsteadOfTheDisplayedConversation() throws {
        _ = NSApplication.shared
        let registry = SessionRegistry { _, _ in
            Issue.record("Updating the menu or pinning a draft started Pi")
            throw CancellationError()
        }
        let first = WindowState(draftText: "First", preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let second = WindowState(draftText: "Second", preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        first.session.draftPinned = true
        second.session.draftPinned = true
        let menu = NSHostingMenu(rootView: ConversationMenu(window: first, showSettings: { _ in }))
        menu.update()
        let unpin = try #require(menu.item(withTitle: "Unpin"))
        #expect(unpin.isEnabled)

        first.libraryTarget = .draft(second.activeDraftHandle)
        let index = menu.index(of: unpin)
        try #require(index >= 0)
        menu.performActionForItem(at: index)
        let displayedDraftPinned = first.session.draftPinned
        let selectedDraftPinned = second.session.draftPinned
        #expect(displayedDraftPinned)
        #expect(!selectedDraftPinned)
    }

    @Test func anUnfocusedConversationMenuStillRoutesToSettings() throws {
        _ = NSApplication.shared
        var settingsTab: SettingsTab?
        let menu = NSHostingMenu(rootView: ConversationMenu(window: nil, showSettings: { settingsTab = $0 }))
        menu.update()
        #expect(menu.item(withTitle: "Pin")?.isEnabled == false)
        let modelMenu = try #require(menu.item(withTitle: "Model & Context")?.submenu)
        modelMenu.update()
        #expect(modelMenu.item(withTitle: "Cycle Model")?.isEnabled == false)
        let index = modelMenu.indexOfItem(withTitle: "Manage Defaults & Scoped Models…")
        try #require(index >= 0)
        modelMenu.performActionForItem(at: index)
        #expect(settingsTab == .defaults)
    }
}
