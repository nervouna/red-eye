import Foundation
import Observation
import SwiftUI

public enum WindowFocusTarget: String, Sendable, Equatable, Hashable {
    case composer
    case conversations
    case sessionInfo
}

public struct DraftConversation: Sendable, Equatable, Identifiable {
    public let handle: SessionHandle
    public var text: String
    public let createdAt: Date
    public var updatedAt: Date
    public var title: String
    public var workspacePath: String?

    public var id: SessionHandle { handle }

    public init(
        handle: SessionHandle = SessionHandle(),
        text: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        title: String? = nil,
        workspacePath: String? = nil
    ) {
        self.handle = handle
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.title = title ?? Self.defaultTitle(for: text)
        self.workspacePath = workspacePath
    }

    public static func defaultTitle(for text: String) -> String {
        let firstLine = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let firstLine, !firstLine.isEmpty else {
            return "New Conversation"
        }
        if firstLine.count <= 60 {
            return firstLine
        }
        return String(firstLine.prefix(60))
    }

    public var isEmptyAndUnused: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && workspacePath == nil
    }
}

@Observable
@MainActor
public final class WindowState {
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
    public private(set) var drafts: [DraftConversation]
    public var activeDraftHandle: SessionHandle

    private let preferencesStore: PreferencesStore?

    public init(
        draftText: String = "",
        preferences: AppPreferences? = nil,
        preferencesStore: PreferencesStore? = PreferencesStore(),
        windowWidth: Double = 1280
    ) {
        let initialDraft = DraftConversation(text: draftText)
        self.preferencesStore = preferencesStore
        self.preferences = (preferences ?? preferencesStore?.load() ?? AppPreferences()).clamped()
        self.windowWidth = windowWidth
        self.lastExplicitlyShownPanel = nil
        self.isTranscriptSearchPresented = false
        self.transcriptSearchQuery = ""
        self.conversationsSearchQuery = ""
        self.focusTarget = .composer
        self.focusRequestCounter = 0
        self.drafts = [initialDraft]
        self.activeDraftHandle = initialDraft.handle
    }

    public var draftText: String {
        get {
            activeDraft?.text ?? ""
        }
        set {
            updateActiveDraft { draft in
                draft.text = newValue
                draft.updatedAt = Date()
                draft.title = DraftConversation.defaultTitle(for: newValue)
            }
        }
    }

    public var selectedConversationTitle: String {
        get {
            activeDraft?.title ?? "New Conversation"
        }
        set {
            updateActiveDraft { draft in
                draft.title = newValue
                draft.updatedAt = Date()
            }
        }
    }

    public var selectedWorkspacePath: String? {
        get {
            activeDraft?.workspacePath
        }
        set {
            updateActiveDraft { draft in
                draft.workspacePath = newValue
                draft.updatedAt = Date()
            }
        }
    }

    private var activeDraft: DraftConversation? {
        drafts.first(where: { $0.handle == activeDraftHandle })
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
        if let current = activeDraft, current.isEmptyAndUnused {
            focusComposer()
            return
        }
        let freshDraft = DraftConversation()
        drafts.append(freshDraft)
        activeDraftHandle = freshDraft.handle
        focusComposer()
    }

    public func selectDraft(_ handle: SessionHandle) {
        guard drafts.contains(where: { $0.handle == handle }) else { return }
        activeDraftHandle = handle
        focusComposer()
    }

    public func updatePanelWidth(panel: PanelKind, width: Double) {
        guard width.isFinite else { return }
        let clampedWidth: Double
        switch panel {
        case .conversations:
            clampedWidth = min(
                max(width, AppPreferences.conversationsWidthRange.lowerBound),
                AppPreferences.conversationsWidthRange.upperBound
            )
            guard abs(preferences.conversationsWidth - clampedWidth) > 0.001 else { return }
            preferences.conversationsWidth = clampedWidth
        case .sessionInfo:
            clampedWidth = min(
                max(width, AppPreferences.sessionInfoWidthRange.lowerBound),
                AppPreferences.sessionInfoWidthRange.upperBound
            )
            guard abs(preferences.sessionInfoWidth - clampedWidth) > 0.001 else { return }
            preferences.sessionInfoWidth = clampedWidth
        }
        persistPreferences()
    }

    private func updateActiveDraft(_ mutate: (inout DraftConversation) -> Void) {
        if let index = drafts.firstIndex(where: { $0.handle == activeDraftHandle }) {
            mutate(&drafts[index])
        } else {
            var freshDraft = DraftConversation(handle: activeDraftHandle)
            mutate(&freshDraft)
            drafts.append(freshDraft)
        }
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
