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

    @MainActor
    @Test("WindowState newConversation preserves non-empty prior drafts and switching restores exact text")
    func newConversationPreservesDraftsAndSwitchingRestoresText() {
        let state = WindowState(preferencesStore: nil, windowWidth: 1280)
        let firstHandle = state.activeDraftHandle
        state.draftText = "First unsent prompt"

        state.newConversation()
        let secondHandle = state.activeDraftHandle
        #expect(secondHandle != firstHandle)
        #expect(state.draftText.isEmpty)
        #expect(state.drafts.count == 2)
        #expect(state.drafts.first(where: { $0.handle == firstHandle })?.text == "First unsent prompt")

        state.draftText = "Second unsent prompt"
        state.newConversation()
        let thirdHandle = state.activeDraftHandle
        #expect(thirdHandle != secondHandle)
        #expect(state.draftText.isEmpty)
        #expect(state.drafts.count == 3)

        state.newConversation()
        #expect(state.activeDraftHandle == thirdHandle)
        #expect(state.drafts.count == 3)

        state.selectDraft(firstHandle)
        #expect(state.activeDraftHandle == firstHandle)
        #expect(state.draftText == "First unsent prompt")

        state.selectDraft(secondHandle)
        #expect(state.activeDraftHandle == secondHandle)
        #expect(state.draftText == "Second unsent prompt")
    }

    @MainActor
    @Test("WindowState updatePanelWidth clamps and persists without redundant writes")
    func updatePanelWidthClampsAndPersistsWithoutRedundantWrites() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyePanelWidthTests-\(UUID().uuidString)", isDirectory: true)
        let prefsURL = tempDir.appendingPathComponent("preferences.json")
        let store = PreferencesStore(fileURL: prefsURL)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = WindowState(
            preferences: AppPreferences(conversationsWidth: 250, sessionInfoWidth: 290),
            preferencesStore: store,
            windowWidth: 1280
        )

        state.updatePanelWidth(panel: .conversations, width: 280)
        #expect(state.preferences.conversationsWidth == 280)
        #expect(store.load().conversationsWidth == 280)

        try FileManager.default.removeItem(at: prefsURL)
        state.updatePanelWidth(panel: .conversations, width: 280)
        #expect(!FileManager.default.fileExists(atPath: prefsURL.path))

        state.updatePanelWidth(panel: .conversations, width: 100)
        #expect(state.preferences.conversationsWidth == AppPreferences.conversationsWidthRange.lowerBound)
        #expect(store.load().conversationsWidth == AppPreferences.conversationsWidthRange.lowerBound)

        state.updatePanelWidth(panel: .conversations, width: 500)
        #expect(state.preferences.conversationsWidth == AppPreferences.conversationsWidthRange.upperBound)
        #expect(store.load().conversationsWidth == AppPreferences.conversationsWidthRange.upperBound)

        state.updatePanelWidth(panel: .sessionInfo, width: 100)
        #expect(state.preferences.sessionInfoWidth == AppPreferences.sessionInfoWidthRange.lowerBound)
        #expect(store.load().sessionInfoWidth == AppPreferences.sessionInfoWidthRange.lowerBound)

        state.updatePanelWidth(panel: .sessionInfo, width: 600)
        #expect(state.preferences.sessionInfoWidth == AppPreferences.sessionInfoWidthRange.upperBound)
        #expect(store.load().sessionInfoWidth == AppPreferences.sessionInfoWidthRange.upperBound)
    }
}
