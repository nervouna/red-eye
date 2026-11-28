import Foundation
import RedEyeKit
import Testing

@Suite("WindowLayout Tests")
struct WindowLayoutTests {
    @Test("1280pt window shows both preferred panels inline")
    func wideWindowShowsBothInline() {
        let prefs = AppPreferences(
            showConversations: true,
            conversationsWidth: 250,
            showSessionInfo: true,
            sessionInfoWidth: 290
        )

        let layout = WindowLayoutPolicy.resolve(
            windowWidth: 1280,
            preferences: prefs,
            lastExplicitlyShownPanel: nil
        )

        #expect(layout.conversations == .inline)
        #expect(layout.sessionInfo == .inline)
        #expect(layout.conversationsWidth == 250)
        #expect(layout.sessionInfoWidth == 290)
    }

    @Test("Narrowing hides session info first, then conversations, protecting 480pt center")
    func narrowingHidesInspectorThenLibrary() {
        let prefs = AppPreferences(
            showConversations: true,
            conversationsWidth: 250,
            showSessionInfo: true,
            sessionInfoWidth: 290
        )

        let medium = WindowLayoutPolicy.resolve(
            windowWidth: 900,
            preferences: prefs,
            lastExplicitlyShownPanel: nil
        )
        #expect(medium.conversations == .inline)
        #expect(medium.sessionInfo == .collapsed)

        let narrow = WindowLayoutPolicy.resolve(
            windowWidth: 650,
            preferences: prefs,
            lastExplicitlyShownPanel: nil
        )
        #expect(narrow.conversations == .collapsed)
        #expect(narrow.sessionInfo == .collapsed)
    }

    @Test("Growing window back restores both inline panels")
    func growingRestoresBothPanels() {
        let prefs = AppPreferences(
            showConversations: true,
            conversationsWidth: 250,
            showSessionInfo: true,
            sessionInfoWidth: 290
        )

        let narrow = WindowLayoutPolicy.resolve(
            windowWidth: 650,
            preferences: prefs,
            lastExplicitlyShownPanel: nil
        )
        #expect(narrow.conversations == .collapsed)
        #expect(narrow.sessionInfo == .collapsed)

        let restored = WindowLayoutPolicy.resolve(
            windowWidth: 1280,
            preferences: prefs,
            lastExplicitlyShownPanel: nil
        )
        #expect(restored.conversations == .inline)
        #expect(restored.sessionInfo == .inline)
    }

    @Test("Explicitly showing a panel when narrow prioritizes it or uses overlay")
    func explicitShowWhenNarrowPrioritizesOrOverlays() {
        let prefs = AppPreferences(
            showConversations: true,
            conversationsWidth: 250,
            showSessionInfo: true,
            sessionInfoWidth: 290
        )

        let mediumPrioritized = WindowLayoutPolicy.resolve(
            windowWidth: 900,
            preferences: prefs,
            lastExplicitlyShownPanel: .sessionInfo
        )
        #expect(mediumPrioritized.sessionInfo == .inline)
        #expect(mediumPrioritized.conversations == .collapsed)

        let veryNarrowOverlay = WindowLayoutPolicy.resolve(
            windowWidth: 650,
            preferences: prefs,
            lastExplicitlyShownPanel: .sessionInfo
        )
        #expect(veryNarrowOverlay.sessionInfo == .overlay)
        #expect(veryNarrowOverlay.conversations == .collapsed)

        let veryNarrowConversationsOverlay = WindowLayoutPolicy.resolve(
            windowWidth: 650,
            preferences: prefs,
            lastExplicitlyShownPanel: .conversations
        )
        #expect(veryNarrowConversationsOverlay.conversations == .overlay)
        #expect(veryNarrowConversationsOverlay.sessionInfo == .collapsed)
    }

    @MainActor
    @Test("WindowState toggling panels preserves draft text and returns focus to composer")
    func windowStateTogglingPreservesDraftAndResetsFocus() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyeWindowStateTests-\(UUID().uuidString)", isDirectory: true)
        let store = PreferencesStore(fileURL: tempDir.appendingPathComponent("prefs.json"))
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = WindowState(
            preferences: AppPreferences(showConversations: true, showSessionInfo: true),
            preferencesStore: store,
            windowWidth: 1280
        )
        state.draftText = "Unsent prompt text"
        state.focusTarget = .conversations

        state.toggleConversations()
        #expect(state.effectiveLayout.conversations == .collapsed)
        #expect(state.draftText == "Unsent prompt text")
        #expect(state.focusTarget == .composer)

        state.focusTarget = .sessionInfo
        state.toggleSessionInfo()
        #expect(state.effectiveLayout.sessionInfo == .collapsed)
        #expect(state.draftText == "Unsent prompt text")
        #expect(state.focusTarget == .composer)

        state.toggleConversations()
        #expect(state.effectiveLayout.conversations == .inline)
        #expect(state.draftText == "Unsent prompt text")
    }

    @MainActor
    @Test("WindowState narrowing does not mutate saved user visibility preferences")
    func narrowingDoesNotMutateSavedPreferences() {
        let state = WindowState(
            preferences: AppPreferences(showConversations: true, showSessionInfo: true),
            preferencesStore: nil,
            windowWidth: 1280
        )

        state.windowWidth = 650
        #expect(state.effectiveLayout.conversations == .collapsed)
        #expect(state.effectiveLayout.sessionInfo == .collapsed)
        #expect(state.preferences.showConversations == true)
        #expect(state.preferences.showSessionInfo == true)

        state.windowWidth = 1280
        #expect(state.effectiveLayout.conversations == .inline)
        #expect(state.effectiveLayout.sessionInfo == .inline)
    }
}
