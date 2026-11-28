import Foundation
import Observation
import SwiftUI

public enum WindowFocusTarget: String, Sendable, Equatable, Hashable {
    case composer
    case conversations
    case sessionInfo
}

@Observable
@MainActor
public final class WindowState {
    public var draftText: String
    public var preferences: AppPreferences
    public var windowWidth: Double {
        didSet {
            reconcileFocusAfterLayoutChange()
        }
    }
    public var lastExplicitlyShownPanel: PanelKind?
    public var isTranscriptSearchPresented: Bool
    public var transcriptSearchQuery: String
    public var conversationsSearchQuery: String
    public var focusTarget: WindowFocusTarget
    public var focusRequestCounter: Int
    public var activeDraftHandle: SessionHandle
    public var selectedConversationTitle: String
    public var selectedWorkspacePath: String?

    private let preferencesStore: PreferencesStore?

    public init(
        draftText: String = "",
        preferences: AppPreferences? = nil,
        preferencesStore: PreferencesStore? = PreferencesStore(),
        windowWidth: Double = 1280
    ) {
        self.draftText = draftText
        self.preferencesStore = preferencesStore
        self.preferences = (preferences ?? preferencesStore?.load() ?? AppPreferences()).clamped()
        self.windowWidth = windowWidth
        self.lastExplicitlyShownPanel = nil
        self.isTranscriptSearchPresented = false
        self.transcriptSearchQuery = ""
        self.conversationsSearchQuery = ""
        self.focusTarget = .composer
        self.focusRequestCounter = 0
        self.activeDraftHandle = SessionHandle()
        self.selectedConversationTitle = "New Conversation"
        self.selectedWorkspacePath = nil
    }

    public var effectiveLayout: WindowLayoutResult {
        WindowLayoutPolicy.resolve(
            windowWidth: windowWidth,
            preferences: preferences,
            lastExplicitlyShownPanel: lastExplicitlyShownPanel
        )
    }

    public func toggleConversations() {
        let isCurrentlyVisible = effectiveLayout.conversations != .collapsed
        if isCurrentlyVisible {
            preferences.showConversations = false
            if lastExplicitlyShownPanel == .conversations {
                lastExplicitlyShownPanel = nil
            }
            if focusTarget == .conversations {
                focusTarget = .composer
                focusRequestCounter += 1
            }
        } else {
            preferences.showConversations = true
            lastExplicitlyShownPanel = .conversations
        }
        persistPreferences()
    }

    public func toggleSessionInfo() {
        let isCurrentlyVisible = effectiveLayout.sessionInfo != .collapsed
        if isCurrentlyVisible {
            preferences.showSessionInfo = false
            if lastExplicitlyShownPanel == .sessionInfo {
                lastExplicitlyShownPanel = nil
            }
            if focusTarget == .sessionInfo {
                focusTarget = .composer
                focusRequestCounter += 1
            }
        } else {
            preferences.showSessionInfo = true
            lastExplicitlyShownPanel = .sessionInfo
        }
        persistPreferences()
    }

    public func dismissOverlay(_ panel: PanelKind) {
        switch panel {
        case .conversations:
            preferences.showConversations = false
            if lastExplicitlyShownPanel == .conversations {
                lastExplicitlyShownPanel = nil
            }
            if focusTarget == .conversations {
                focusTarget = .composer
                focusRequestCounter += 1
            }
        case .sessionInfo:
            preferences.showSessionInfo = false
            if lastExplicitlyShownPanel == .sessionInfo {
                lastExplicitlyShownPanel = nil
            }
            if focusTarget == .sessionInfo {
                focusTarget = .composer
                focusRequestCounter += 1
            }
        }
        persistPreferences()
    }

    public func setGroupingMode(_ mode: ConversationGroupingMode) {
        preferences.groupingMode = mode
        persistPreferences()
    }

    public func newConversation() {
        activeDraftHandle = SessionHandle()
        draftText = ""
        selectedConversationTitle = "New Conversation"
        selectedWorkspacePath = nil
        focusComposer()
    }

    public func focusComposer() {
        focusTarget = .composer
        focusRequestCounter += 1
    }

    public func findInConversation() {
        isTranscriptSearchPresented = true
    }

    public func searchConversations() {
        if effectiveLayout.conversations == .collapsed {
            preferences.showConversations = true
            lastExplicitlyShownPanel = .conversations
            persistPreferences()
        }
        focusTarget = .conversations
        focusRequestCounter += 1
    }

    private func reconcileFocusAfterLayoutChange() {
        let layout = effectiveLayout
        if focusTarget == .conversations && layout.conversations == .collapsed {
            focusTarget = .composer
            focusRequestCounter += 1
        } else if focusTarget == .sessionInfo && layout.sessionInfo == .collapsed {
            focusTarget = .composer
            focusRequestCounter += 1
        }
    }

    private func persistPreferences() {
        guard let preferencesStore else { return }
        try? preferencesStore.save(preferences)
    }
}

private struct WindowStateFocusedValueKey: FocusedValueKey {
    typealias Value = WindowState
}

public extension FocusedValues {
    var windowState: WindowState? {
        get { self[WindowStateFocusedValueKey.self] }
        set { self[WindowStateFocusedValueKey.self] = newValue }
    }
}
