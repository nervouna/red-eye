import Foundation

public enum PanelKind: String, Sendable, Equatable {
    case conversations
    case sessionInfo
}

public enum PanelDisplayMode: String, Sendable, Equatable {
    case inline
    case overlay
    case collapsed
}

public struct WindowLayoutResult: Sendable, Equatable {
    public let conversations: PanelDisplayMode
    public let sessionInfo: PanelDisplayMode
    public let conversationsWidth: Double
    public let sessionInfoWidth: Double

    public init(
        conversations: PanelDisplayMode,
        sessionInfo: PanelDisplayMode,
        conversationsWidth: Double,
        sessionInfoWidth: Double
    ) {
        self.conversations = conversations
        self.sessionInfo = sessionInfo
        self.conversationsWidth = conversationsWidth
        self.sessionInfoWidth = sessionInfoWidth
    }
}

public enum WindowLayoutPolicy {
    public static let minimumCenterWidth: Double = 480

    public static func resolve(
        windowWidth: Double,
        preferences: AppPreferences,
        lastExplicitlyShownPanel: PanelKind?
    ) -> WindowLayoutResult {
        let clamped = preferences.clamped()
        let leftWidth = clamped.conversationsWidth
        let rightWidth = clamped.sessionInfoWidth
        let wantLeft = clamped.showConversations
        let wantRight = clamped.showSessionInfo

        if !wantLeft && !wantRight {
            return WindowLayoutResult(
                conversations: .collapsed,
                sessionInfo: .collapsed,
                conversationsWidth: leftWidth,
                sessionInfoWidth: rightWidth
            )
        }

        if wantLeft && wantRight {
            if leftWidth + rightWidth + minimumCenterWidth <= windowWidth {
                return WindowLayoutResult(
                    conversations: .inline,
                    sessionInfo: .inline,
                    conversationsWidth: leftWidth,
                    sessionInfoWidth: rightWidth
                )
            }

            switch lastExplicitlyShownPanel {
            case .sessionInfo:
                let rightMode: PanelDisplayMode = rightWidth + minimumCenterWidth <= windowWidth ? .inline : .overlay
                return WindowLayoutResult(
                    conversations: .collapsed,
                    sessionInfo: rightMode,
                    conversationsWidth: leftWidth,
                    sessionInfoWidth: rightWidth
                )
            case .conversations:
                let leftMode: PanelDisplayMode = leftWidth + minimumCenterWidth <= windowWidth ? .inline : .overlay
                return WindowLayoutResult(
                    conversations: leftMode,
                    sessionInfo: .collapsed,
                    conversationsWidth: leftWidth,
                    sessionInfoWidth: rightWidth
                )
            case nil:
                let leftMode: PanelDisplayMode = leftWidth + minimumCenterWidth <= windowWidth ? .inline : .collapsed
                return WindowLayoutResult(
                    conversations: leftMode,
                    sessionInfo: .collapsed,
                    conversationsWidth: leftWidth,
                    sessionInfoWidth: rightWidth
                )
            }
        }

        if wantLeft {
            if leftWidth + minimumCenterWidth <= windowWidth {
                return WindowLayoutResult(
                    conversations: .inline,
                    sessionInfo: .collapsed,
                    conversationsWidth: leftWidth,
                    sessionInfoWidth: rightWidth
                )
            }
            let mode: PanelDisplayMode = lastExplicitlyShownPanel == .conversations ? .overlay : .collapsed
            return WindowLayoutResult(
                conversations: mode,
                sessionInfo: .collapsed,
                conversationsWidth: leftWidth,
                sessionInfoWidth: rightWidth
            )
        }

        if rightWidth + minimumCenterWidth <= windowWidth {
            return WindowLayoutResult(
                conversations: .collapsed,
                sessionInfo: .inline,
                conversationsWidth: leftWidth,
                sessionInfoWidth: rightWidth
            )
        }
        let mode: PanelDisplayMode = lastExplicitlyShownPanel == .sessionInfo ? .overlay : .collapsed
        return WindowLayoutResult(
            conversations: .collapsed,
            sessionInfo: mode,
            conversationsWidth: leftWidth,
            sessionInfoWidth: rightWidth
        )
    }
}
