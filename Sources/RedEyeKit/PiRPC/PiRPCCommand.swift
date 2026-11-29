import Foundation

public struct PiImageContent: Codable, Equatable, Hashable, Sendable {
    public let type: String
    public let data: String
    public let mimeType: String

    public init(data: String, mimeType: String) {
        self.type = "image"
        self.data = data
        self.mimeType = mimeType
    }
}

public enum StreamingBehavior: String, Codable, Equatable, Hashable, Sendable {
    case steer
    case followUp
}

public enum QueueDeliveryMode: String, Codable, Equatable, Hashable, Sendable {
    case all
    case oneAtATime = "one-at-a-time"
}

public enum ThinkingLevel: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case off
    case minimal
    case low
    case medium
    case high
    case xhigh
    case max
}

public enum PiRPCCommand: Equatable, Hashable, Sendable {
    case prompt(message: String, images: [PiImageContent]? = nil, streamingBehavior: StreamingBehavior? = nil)
    case steer(message: String, images: [PiImageContent]? = nil)
    case followUp(message: String, images: [PiImageContent]? = nil)
    case setSteeringMode(QueueDeliveryMode)
    case setFollowUpMode(QueueDeliveryMode)
    case clearQueue
    case abort
    case getState
    case getMessages
    case getAvailableModels
    case setModel(provider: String, modelId: String)
    case cycleModel
    case getAvailableThinkingLevels
    case setThinkingLevel(ThinkingLevel)
    case cycleThinkingLevel
    case compact(customInstructions: String? = nil)
    case setAutoCompaction(enabled: Bool)
    case setAutoRetry(enabled: Bool)
    case abortRetry
    case bash(command: String, excludeFromContext: Bool? = nil)
    case abortBash
    case newSession(parentSession: String? = nil)
    case switchSession(sessionPath: String)
    case setSessionName(name: String)
    case getForkMessages
    case fork(entryId: String)
    case clone
    case getEntries(since: String? = nil)
    case getTree
    case getSessionStats
    case getLastAssistantText
    case getCommands
    case exportHTML(outputPath: String? = nil)

    public var wireType: String {
        switch self {
        case .prompt: "prompt"
        case .steer: "steer"
        case .followUp: "follow_up"
        case .setSteeringMode: "set_steering_mode"
        case .setFollowUpMode: "set_follow_up_mode"
        case .clearQueue: "clear_queue"
        case .abort: "abort"
        case .getState: "get_state"
        case .getMessages: "get_messages"
        case .getAvailableModels: "get_available_models"
        case .setModel: "set_model"
        case .cycleModel: "cycle_model"
        case .getAvailableThinkingLevels: "get_available_thinking_levels"
        case .setThinkingLevel: "set_thinking_level"
        case .cycleThinkingLevel: "cycle_thinking_level"
        case .compact: "compact"
        case .setAutoCompaction: "set_auto_compaction"
        case .setAutoRetry: "set_auto_retry"
        case .abortRetry: "abort_retry"
        case .bash: "bash"
        case .abortBash: "abort_bash"
        case .newSession: "new_session"
        case .switchSession: "switch_session"
        case .setSessionName: "set_session_name"
        case .getForkMessages: "get_fork_messages"
        case .fork: "fork"
        case .clone: "clone"
        case .getEntries: "get_entries"
        case .getTree: "get_tree"
        case .getSessionStats: "get_session_stats"
        case .getLastAssistantText: "get_last_assistant_text"
        case .getCommands: "get_commands"
        case .exportHTML: "export_html"
        }
    }
}

public struct PiRPCCommandEnvelope: Encodable, Equatable, Hashable, Sendable {
    public let id: String
    public let command: PiRPCCommand

    public init(id: String = UUID().uuidString, command: PiRPCCommand) {
        self.id = id
        self.command = command
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case type
        case message
        case images
        case streamingBehavior
        case mode
        case provider
        case modelId
        case level
        case customInstructions
        case enabled
        case command
        case excludeFromContext
        case parentSession
        case sessionPath
        case name
        case entryId
        case since
        case outputPath
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(command.wireType, forKey: .type)

        switch command {
        case let .prompt(message, images, streamingBehavior):
            try container.encode(message, forKey: .message)
            try container.encodeIfPresent(images, forKey: .images)
            try container.encodeIfPresent(streamingBehavior, forKey: .streamingBehavior)
        case let .steer(message, images), let .followUp(message, images):
            try container.encode(message, forKey: .message)
            try container.encodeIfPresent(images, forKey: .images)
        case let .setSteeringMode(mode), let .setFollowUpMode(mode):
            try container.encode(mode, forKey: .mode)
        case .clearQueue, .abort, .getState, .getMessages, .getAvailableModels,
             .cycleModel, .getAvailableThinkingLevels, .cycleThinkingLevel,
             .abortRetry, .abortBash, .getForkMessages, .clone, .getTree,
             .getSessionStats, .getLastAssistantText, .getCommands:
            break
        case let .setModel(provider, modelId):
            try container.encode(provider, forKey: .provider)
            try container.encode(modelId, forKey: .modelId)
        case let .setThinkingLevel(level):
            try container.encode(level, forKey: .level)
        case let .compact(customInstructions):
            try container.encodeIfPresent(customInstructions, forKey: .customInstructions)
        case let .setAutoCompaction(enabled), let .setAutoRetry(enabled):
            try container.encode(enabled, forKey: .enabled)
        case let .bash(shellCommand, excludeFromContext):
            try container.encode(shellCommand, forKey: .command)
            try container.encodeIfPresent(excludeFromContext, forKey: .excludeFromContext)
        case let .newSession(parentSession):
            try container.encodeIfPresent(parentSession, forKey: .parentSession)
        case let .switchSession(sessionPath):
            try container.encode(sessionPath, forKey: .sessionPath)
        case let .setSessionName(name):
            try container.encode(name, forKey: .name)
        case let .fork(entryId):
            try container.encode(entryId, forKey: .entryId)
        case let .getEntries(since):
            try container.encodeIfPresent(since, forKey: .since)
        case let .exportHTML(outputPath):
            try container.encodeIfPresent(outputPath, forKey: .outputPath)
        }
    }

    public func encodeLineData() throws -> Data {
        let encoder = JSONEncoder()
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }

    public func encodeLine() throws -> String {
        let data = try encodeLineData()
        return String(decoding: data, as: UTF8.self)
    }
}
