import Foundation

public enum PromptDisposition: String, Codable, Equatable, Hashable, Sendable {
    case started
    case queued
    case handled
}

public enum QueuedInputDisposition: String, Codable, Equatable, Hashable, Sendable {
    case queued
    case handled
}

public struct RPCSessionState: Codable, Equatable, Hashable, Sendable {
    public let model: JSONValue?
    public let thinkingLevel: ThinkingLevel
    public let isStreaming: Bool
    public let isCompacting: Bool
    public let steeringMode: QueueDeliveryMode
    public let followUpMode: QueueDeliveryMode
    public let sessionFile: String?
    public let sessionId: String
    public let sessionName: String?
    public let autoCompactionEnabled: Bool
    public let messageCount: Int
    public let pendingMessageCount: Int
}

public struct ClearQueueResult: Codable, Equatable, Hashable, Sendable {
    public let steering: [String]
    public let followUp: [String]
}

public struct GetEntriesResult: Codable, Equatable, Hashable, Sendable {
    public let entries: [JSONValue]
    public let leafId: String?
}

public struct SessionTokenStats: Codable, Equatable, Hashable, Sendable {
    public let input: Int
    public let output: Int
    public let cacheRead: Int
    public let cacheWrite: Int
    public let total: Int
}

public struct SessionContextUsage: Codable, Equatable, Hashable, Sendable {
    public let tokens: Int?
    public let contextWindow: Int
    public let percent: Double?
}

public struct SessionStats: Codable, Equatable, Hashable, Sendable {
    public let sessionFile: String?
    public let sessionId: String
    public let userMessages: Int
    public let assistantMessages: Int
    public let toolCalls: Int
    public let toolResults: Int
    public let totalMessages: Int
    public let tokens: SessionTokenStats
    public let cost: Double
    public let contextUsage: SessionContextUsage?
}

public enum RPCSlashCommandSource: String, Codable, Equatable, Hashable, Sendable {
    case `extension`
    case prompt
    case skill
}

public enum SourceScope: String, Codable, Equatable, Hashable, Sendable {
    case user
    case project
    case temporary
}

public enum SourceOrigin: String, Codable, Equatable, Hashable, Sendable {
    case package
    case topLevel = "top-level"
}

public struct SourceInfo: Codable, Equatable, Hashable, Sendable {
    public let path: String
    public let source: String
    public let scope: SourceScope
    public let origin: SourceOrigin
    public let baseDir: String?
    public let changelogPath: String?
}

public struct RPCSlashCommand: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let description: String?
    public let source: RPCSlashCommandSource
    public let sourceInfo: SourceInfo
}

public struct GetCommandsResult: Codable, Equatable, Hashable, Sendable {
    public let commands: [RPCSlashCommand]
}

public struct GetAvailableModelsResult: Codable, Equatable, Hashable, Sendable {
    public let models: [JSONValue]
}

public struct GetAvailableThinkingLevelsResult: Codable, Equatable, Hashable, Sendable {
    public let levels: [ThinkingLevel]
}

public struct ForkMessage: Codable, Equatable, Hashable, Sendable {
    public let entryId: String
    public let text: String
}

public struct GetForkMessagesResult: Codable, Equatable, Hashable, Sendable {
    public let messages: [ForkMessage]
}

public struct GetLastAssistantTextResult: Codable, Equatable, Hashable, Sendable {
    public let text: String?
}

public struct CancelledResult: Codable, Equatable, Hashable, Sendable {
    public let cancelled: Bool
}

public struct ForkResult: Codable, Equatable, Hashable, Sendable {
    public let text: String
    public let cancelled: Bool
}

public struct ExportHTMLResult: Codable, Equatable, Hashable, Sendable {
    public let path: String
}

private struct DispositionBox: Decodable {
    let disposition: PromptDisposition
}

private struct QueuedDispositionBox: Decodable {
    let disposition: QueuedInputDisposition
}

public struct PiRPCResponse: Equatable, Hashable, Sendable {
    public let id: String?
    public let command: String?
    public let success: Bool
    public let data: JSONValue?
    public let error: String?

    public init(id: String? = nil, command: String? = nil, success: Bool, data: JSONValue? = nil, error: String? = nil) {
        self.id = id
        self.command = command
        self.success = success
        self.data = data
        self.error = error
    }

    public func decodeData<T: Decodable>(_ type: T.Type) throws -> T {
        guard let data else {
            throw PiRPCDecodeError.missingField("data")
        }
        let encoded = try JSONEncoder().encode(data)
        do {
            return try JSONDecoder().decode(T.self, from: encoded)
        } catch {
            throw PiRPCDecodeError.invalidField(name: "data", detail: error.localizedDescription)
        }
    }

    public func decodeSessionState() throws -> RPCSessionState {
        try decodeData(RPCSessionState.self)
    }

    public func decodePromptDisposition() throws -> PromptDisposition {
        try decodeData(DispositionBox.self).disposition
    }

    public func decodeQueuedInputDisposition() throws -> QueuedInputDisposition {
        try decodeData(QueuedDispositionBox.self).disposition
    }

    public func decodeClearQueue() throws -> ClearQueueResult {
        try decodeData(ClearQueueResult.self)
    }

    public func decodeEntries() throws -> GetEntriesResult {
        try decodeData(GetEntriesResult.self)
    }

    public func decodeSessionStats() throws -> SessionStats {
        try decodeData(SessionStats.self)
    }

    public func decodeCommands() throws -> [RPCSlashCommand] {
        try decodeData(GetCommandsResult.self).commands
    }

    public func decodeAvailableModels() throws -> [JSONValue] {
        try decodeData(GetAvailableModelsResult.self).models
    }

    public func decodeAvailableThinkingLevels() throws -> [ThinkingLevel] {
        try decodeData(GetAvailableThinkingLevelsResult.self).levels
    }

    public func decodeForkMessages() throws -> [ForkMessage] {
        try decodeData(GetForkMessagesResult.self).messages
    }

    public func decodeLastAssistantText() throws -> String? {
        try decodeData(GetLastAssistantTextResult.self).text
    }

    public func decodeCancelled() throws -> Bool {
        try decodeData(CancelledResult.self).cancelled
    }

    public func decodeForkResult() throws -> ForkResult {
        try decodeData(ForkResult.self)
    }

    public func decodeExportHTML() throws -> ExportHTMLResult {
        try decodeData(ExportHTMLResult.self)
    }
}
