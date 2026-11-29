import Foundation

public struct SessionUsageTotals: Equatable, Hashable, Sendable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int
    public let totalTokens: Int
    public let cost: Double
    public let userMessages: Int
    public let assistantMessages: Int
    public let toolCalls: Int
    public let toolResults: Int
    public let totalMessages: Int

    public init(
        inputTokens: Int,
        outputTokens: Int,
        cacheReadTokens: Int,
        cacheWriteTokens: Int,
        totalTokens: Int,
        cost: Double,
        userMessages: Int,
        assistantMessages: Int,
        toolCalls: Int,
        toolResults: Int,
        totalMessages: Int
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.totalTokens = totalTokens
        self.cost = cost
        self.userMessages = userMessages
        self.assistantMessages = assistantMessages
        self.toolCalls = toolCalls
        self.toolResults = toolResults
        self.totalMessages = totalMessages
    }

    public init(from stats: SessionStats) {
        self.inputTokens = stats.tokens.input
        self.outputTokens = stats.tokens.output
        self.cacheReadTokens = stats.tokens.cacheRead
        self.cacheWriteTokens = stats.tokens.cacheWrite
        self.totalTokens = stats.tokens.total
        self.cost = stats.cost
        self.userMessages = stats.userMessages
        self.assistantMessages = stats.assistantMessages
        self.toolCalls = stats.toolCalls
        self.toolResults = stats.toolResults
        self.totalMessages = stats.totalMessages
    }
}

public enum ContextUsageInvalidationReason: String, Equatable, Hashable, Sendable {
    case modelChanged
    case branchSwitched
    case compacted
    case sessionReset
}

public struct ContextUsageSnapshot: Equatable, Hashable, Sendable {
    public static let unavailableAccessibleLabel = "Context not available"

    public static let empty = ContextUsageSnapshot(
        usedTokens: nil,
        contextWindow: nil,
        isStale: false,
        lastUpdated: nil,
        selectedModel: nil,
        answeringModel: nil,
        lifetimeUsage: nil,
        invalidationReason: nil
    )

    public let usedTokens: Int?
    public let contextWindow: Int?
    public let percent: Double?
    public let isStale: Bool
    public let lastUpdated: Date?
    public let selectedModel: String?
    public let answeringModel: String?
    public let lifetimeUsage: SessionUsageTotals?
    public let invalidationReason: ContextUsageInvalidationReason?

    public var isAvailable: Bool {
        percent != nil
    }

    var hasUsageMetrics: Bool {
        percent != nil || usedTokens != nil || lifetimeUsage != nil
    }

    public var ringDisplayText: String {
        guard let percent else {
            return "-"
        }
        return "\(Int(percent.rounded()))%"
    }

    public var accessibleLabel: String {
        guard let percent, let usedTokens, let contextWindow else {
            return Self.unavailableAccessibleLabel
        }
        return "\(Int(percent.rounded()))% context used, \(usedTokens) of \(contextWindow) tokens"
    }

    public init(
        usedTokens: Int?,
        contextWindow: Int?,
        isStale: Bool = false,
        lastUpdated: Date? = nil,
        selectedModel: String? = nil,
        answeringModel: String? = nil,
        lifetimeUsage: SessionUsageTotals? = nil,
        invalidationReason: ContextUsageInvalidationReason? = nil
    ) {
        if let usedTokens, let contextWindow, usedTokens >= 0, contextWindow > 0 {
            let rawPercent = (Double(usedTokens) / Double(contextWindow)) * 100.0
            self.usedTokens = usedTokens
            self.contextWindow = contextWindow
            self.percent = min(max(rawPercent, 0.0), 100.0)
        } else {
            self.usedTokens = nil
            self.contextWindow = nil
            self.percent = nil
        }

        self.isStale = isStale
        self.lastUpdated = lastUpdated
        self.selectedModel = selectedModel
        self.answeringModel = answeringModel
        self.lifetimeUsage = lifetimeUsage
        self.invalidationReason = invalidationReason
    }

    public func updating(
        from stats: SessionStats,
        selectedModel: String? = nil,
        answeringModel: String? = nil,
        now: Date = Date()
    ) -> ContextUsageSnapshot {
        ContextUsageSnapshot(
            usedTokens: stats.contextUsage?.tokens,
            contextWindow: stats.contextUsage?.contextWindow,
            isStale: false,
            lastUpdated: now,
            selectedModel: selectedModel ?? self.selectedModel,
            answeringModel: answeringModel ?? self.answeringModel,
            lifetimeUsage: SessionUsageTotals(from: stats),
            invalidationReason: nil
        )
    }

    public func invalidated(
        reason: ContextUsageInvalidationReason,
        newSelectedModel: String? = nil
    ) -> ContextUsageSnapshot {
        ContextUsageSnapshot(
            usedTokens: nil,
            contextWindow: nil,
            isStale: true,
            lastUpdated: lastUpdated,
            selectedModel: newSelectedModel ?? selectedModel,
            answeringModel: reason == .modelChanged ? nil : answeringModel,
            lifetimeUsage: lifetimeUsage,
            invalidationReason: reason
        )
    }
}
