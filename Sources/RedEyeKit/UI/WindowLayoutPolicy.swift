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

public struct HeaderChromeMetrics: Sendable, Equatable {
    public let height: Double
    public let topOffset: Double
    public let leadingClearance: Double

    public init(height: Double, topOffset: Double, leadingClearance: Double) {
        self.height = height
        self.topOffset = topOffset
        self.leadingClearance = leadingClearance
    }
}

public enum WindowLayoutPolicy {
    public static let minimumCenterWidth: Double = 480
    private static let splitDividerWidth: Double = 1
    public static let headerHeight: Double = 40
    public static let trafficLightClearance: Double = 76
    public static let chromeControlWidth: Double = 26
    public static let chromeControlSpacing: Double = 4

    public static func headerMetrics(
        conversations: PanelDisplayMode,
        hasNeedsInputBadge: Bool = false
    ) -> HeaderChromeMetrics {
        let leadingClearance: Double
        if conversations == .inline {
            leadingClearance = 0
        } else {
            let baseControls = 2 * chromeControlWidth + chromeControlSpacing
            let attentionControl = (conversations == .collapsed && hasNeedsInputBadge)
                ? (chromeControlSpacing + chromeControlWidth)
                : 0
            leadingClearance = trafficLightClearance + baseControls + attentionControl
        }
        return HeaderChromeMetrics(
            height: headerHeight,
            topOffset: 0,
            leadingClearance: leadingClearance
        )
    }

    static func splitSizingKey(for windowWidth: Double) -> [Bool] {
        let panelRoom = windowWidth - minimumCenterWidth
        let leadingMinimum = AppPreferences.conversationsWidthRange.lowerBound + splitDividerWidth
        let trailingMinimum = AppPreferences.sessionInfoWidthRange.lowerBound + splitDividerWidth
        return [
            panelRoom >= leadingMinimum,
            panelRoom >= trailingMinimum,
            panelRoom >= leadingMinimum + trailingMinimum
        ]
    }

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
        let leftFits = leftWidth + splitDividerWidth + minimumCenterWidth <= windowWidth
        let rightFits = rightWidth + splitDividerWidth + minimumCenterWidth <= windowWidth

        if !wantLeft && !wantRight {
            return WindowLayoutResult(
                conversations: .collapsed,
                sessionInfo: .collapsed,
                conversationsWidth: leftWidth,
                sessionInfoWidth: rightWidth
            )
        }

        if wantLeft && wantRight {
            if leftWidth + rightWidth + 2 * splitDividerWidth + minimumCenterWidth <= windowWidth {
                return WindowLayoutResult(
                    conversations: .inline,
                    sessionInfo: .inline,
                    conversationsWidth: leftWidth,
                    sessionInfoWidth: rightWidth
                )
            }

            switch lastExplicitlyShownPanel {
            case .sessionInfo:
                let rightMode: PanelDisplayMode = rightFits ? .inline : .overlay
                return WindowLayoutResult(
                    conversations: .collapsed,
                    sessionInfo: rightMode,
                    conversationsWidth: leftWidth,
                    sessionInfoWidth: rightWidth
                )
            case .conversations:
                let leftMode: PanelDisplayMode = leftFits ? .inline : .overlay
                return WindowLayoutResult(
                    conversations: leftMode,
                    sessionInfo: .collapsed,
                    conversationsWidth: leftWidth,
                    sessionInfoWidth: rightWidth
                )
            case nil:
                let leftMode: PanelDisplayMode = leftFits ? .inline : .collapsed
                return WindowLayoutResult(
                    conversations: leftMode,
                    sessionInfo: .collapsed,
                    conversationsWidth: leftWidth,
                    sessionInfoWidth: rightWidth
                )
            }
        }

        if wantLeft {
            if leftFits {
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

        if rightFits {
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
