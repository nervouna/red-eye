import Foundation

public enum PiRPCDecodeError: Error, Equatable, Sendable {
    case invalidJSON(String)
    case expectedObject
    case missingField(String)
    case invalidField(name: String, detail: String)
}

public enum CompactionReason: String, Codable, Equatable, Hashable, Sendable {
    case manual
    case threshold
    case overflow
}

public enum SummarizationRetrySource: Equatable, Hashable, Sendable {
    case branchSummary
    case compaction(reason: CompactionReason)
}

public enum AssistantMessageEvent: Equatable, Hashable, Sendable {
    case start
    case textStart(contentIndex: Int)
    case textDelta(contentIndex: Int, delta: String)
    case textEnd(contentIndex: Int, content: String)
    case thinkingStart(contentIndex: Int)
    case thinkingDelta(contentIndex: Int, delta: String)
    case thinkingEnd(contentIndex: Int, content: String)
    case toolcallStart(contentIndex: Int, id: String?, toolName: String?)
    case toolcallDelta(contentIndex: Int, delta: String)
    case toolcallEnd(contentIndex: Int, toolCall: JSONValue)
    case done(reason: String, message: JSONValue)
    case error(reason: String, error: JSONValue)

    public var eventType: String {
        switch self {
        case .start: "start"
        case .textStart: "text_start"
        case .textDelta: "text_delta"
        case .textEnd: "text_end"
        case .thinkingStart: "thinking_start"
        case .thinkingDelta: "thinking_delta"
        case .thinkingEnd: "thinking_end"
        case .toolcallStart: "toolcall_start"
        case .toolcallDelta: "toolcall_delta"
        case .toolcallEnd: "toolcall_end"
        case .done: "done"
        case .error: "error"
        }
    }

    public var contentIndex: Int? {
        switch self {
        case .start, .done, .error:
            nil
        case let .textStart(contentIndex),
             let .textDelta(contentIndex, _),
             let .textEnd(contentIndex, _),
             let .thinkingStart(contentIndex),
             let .thinkingDelta(contentIndex, _),
             let .thinkingEnd(contentIndex, _),
             let .toolcallStart(contentIndex, _, _),
             let .toolcallDelta(contentIndex, _),
             let .toolcallEnd(contentIndex, _):
            contentIndex
        }
    }
}

public struct MessageUpdatePayload: Equatable, Hashable, Sendable {
    public let usage: JSONValue?
    public let assistantMessageEvent: AssistantMessageEvent
}

public enum PiRPCEvent: Equatable, Hashable, Sendable {
    case agentStart
    case agentEnd(messages: [JSONValue], willRetry: Bool)
    case agentSettled(aborted: Bool)
    case turnStart
    case turnEnd(message: JSONValue, toolResults: [JSONValue])
    case messageStart(message: JSONValue)
    case messageUpdate(MessageUpdatePayload)
    case messageEnd(message: JSONValue)
    case toolExecutionStart(toolCallId: String, toolName: String, args: JSONValue, parentToolCallId: String?)
    case toolExecutionUpdate(toolCallId: String, toolName: String, args: JSONValue, partialResult: JSONValue, parentToolCallId: String?)
    case toolExecutionEnd(toolCallId: String, toolName: String, result: JSONValue, isError: Bool, durationMs: Double?, parentToolCallId: String?)
    case queueUpdate(steering: [String], followUp: [String])
    case entryAppended(entry: JSONValue)
    case sessionInfoChanged(name: String?)
    case thinkingLevelChanged(level: ThinkingLevel)
    case compactionStart(reason: CompactionReason)
    case compactionEnd(reason: CompactionReason, result: JSONValue?, aborted: Bool, willRetry: Bool, errorMessage: String?)
    case autoRetryStart(attempt: Int, maxAttempts: Int, delayMs: Double, errorMessage: String)
    case autoRetryEnd(success: Bool, attempt: Int, finalError: String?)
    case summarizationRetryScheduled(attempt: Int, maxAttempts: Int, delayMs: Double, errorMessage: String)
    case summarizationRetryAttemptStart(source: SummarizationRetrySource)
    case summarizationRetryFinished
    case bashExecutionUpdate(id: String?, delta: String)
    case extensionError(extensionPath: String, event: String, error: String)

    public var eventType: String {
        switch self {
        case .agentStart: "agent_start"
        case .agentEnd: "agent_end"
        case .agentSettled: "agent_settled"
        case .turnStart: "turn_start"
        case .turnEnd: "turn_end"
        case .messageStart: "message_start"
        case .messageUpdate: "message_update"
        case .messageEnd: "message_end"
        case .toolExecutionStart: "tool_execution_start"
        case .toolExecutionUpdate: "tool_execution_update"
        case .toolExecutionEnd: "tool_execution_end"
        case .queueUpdate: "queue_update"
        case .entryAppended: "entry_appended"
        case .sessionInfoChanged: "session_info_changed"
        case .thinkingLevelChanged: "thinking_level_changed"
        case .compactionStart: "compaction_start"
        case .compactionEnd: "compaction_end"
        case .autoRetryStart: "auto_retry_start"
        case .autoRetryEnd: "auto_retry_end"
        case .summarizationRetryScheduled: "summarization_retry_scheduled"
        case .summarizationRetryAttemptStart: "summarization_retry_attempt_start"
        case .summarizationRetryFinished: "summarization_retry_finished"
        case .bashExecutionUpdate: "bash_execution_update"
        case .extensionError: "extension_error"
        }
    }

    var isDroppable: Bool {
        switch self {
        case .messageUpdate, .toolExecutionUpdate, .bashExecutionUpdate:
            true
        case .agentStart, .agentEnd, .agentSettled, .turnStart, .turnEnd,
             .messageStart, .messageEnd, .toolExecutionStart, .toolExecutionEnd,
             .queueUpdate, .entryAppended, .sessionInfoChanged, .thinkingLevelChanged,
             .compactionStart, .compactionEnd, .autoRetryStart, .autoRetryEnd,
             .summarizationRetryScheduled, .summarizationRetryAttemptStart,
             .summarizationRetryFinished, .extensionError:
            false
        }
    }
}

public enum PiRPCInboundRecord: Equatable, Hashable, Sendable {
    case response(PiRPCResponse)
    case extensionUIRequest(ExtensionUIRequest)
    case event(PiRPCEvent)
    case unknownInformational(type: String)

    var isDroppable: Bool {
        switch self {
        case .unknownInformational:
            true
        case let .event(event):
            event.isDroppable
        case .response, .extensionUIRequest:
            false
        }
    }

    public static func decode(line: String) throws -> PiRPCInboundRecord {
        try decode(data: Data(line.utf8))
    }

    public static func decode(data: Data) throws -> PiRPCInboundRecord {
        let rootValue: JSONValue
        do {
            rootValue = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw PiRPCDecodeError.invalidJSON(error.localizedDescription)
        }

        guard let object = rootValue.objectValue else {
            throw PiRPCDecodeError.expectedObject
        }

        let recordType = try object.requiredString("type")

        switch recordType {
        case "response":
            return .response(try decodeResponse(from: object))
        case "extension_ui_request":
            return .extensionUIRequest(try ExtensionUIRequest.decode(from: object))
        case "agent_start":
            return .event(.agentStart)
        case "agent_end":
            let messages = try object.requiredArray("messages")
            let willRetry = try object.optionalBool("willRetry") ?? false
            return .event(.agentEnd(messages: messages, willRetry: willRetry))
        case "agent_settled":
            return .event(.agentSettled(aborted: try object.requiredBool("aborted")))
        case "turn_start":
            return .event(.turnStart)
        case "turn_end":
            let message = try object.requiredValue("message")
            let toolResults = try object.requiredArray("toolResults")
            return .event(.turnEnd(message: message, toolResults: toolResults))
        case "message_start":
            return .event(.messageStart(message: try object.requiredValue("message")))
        case "message_update":
            let usage = object["usage"].flatMap { $0.isNull ? nil : $0 }
            let deltaObject = try object.requiredObject("assistantMessageEvent")
            let delta = try decodeAssistantMessageEvent(from: deltaObject)
            return .event(.messageUpdate(MessageUpdatePayload(usage: usage, assistantMessageEvent: delta)))
        case "message_end":
            return .event(.messageEnd(message: try object.requiredValue("message")))
        case "tool_execution_start":
            return .event(.toolExecutionStart(
                toolCallId: try object.requiredString("toolCallId"),
                toolName: try object.requiredString("toolName"),
                args: try object.requiredValue("args"),
                parentToolCallId: try object.optionalString("parentToolCallId")
            ))
        case "tool_execution_update":
            return .event(.toolExecutionUpdate(
                toolCallId: try object.requiredString("toolCallId"),
                toolName: try object.requiredString("toolName"),
                args: try object.requiredValue("args"),
                partialResult: try object.requiredValue("partialResult"),
                parentToolCallId: try object.optionalString("parentToolCallId")
            ))
        case "tool_execution_end":
            return .event(.toolExecutionEnd(
                toolCallId: try object.requiredString("toolCallId"),
                toolName: try object.requiredString("toolName"),
                result: try object.requiredValue("result"),
                isError: try object.requiredBool("isError"),
                durationMs: try object.optionalDouble("durationMs"),
                parentToolCallId: try object.optionalString("parentToolCallId")
            ))
        case "queue_update":
            return .event(.queueUpdate(
                steering: try object.requiredStringArray("steering"),
                followUp: try object.requiredStringArray("followUp")
            ))
        case "entry_appended":
            return .event(.entryAppended(entry: try object.requiredValue("entry")))
        case "session_info_changed":
            return .event(.sessionInfoChanged(name: try object.optionalString("name")))
        case "thinking_level_changed":
            let rawLevel = try object.requiredString("level")
            guard let level = ThinkingLevel(rawValue: rawLevel) else {
                throw PiRPCDecodeError.invalidField(name: "level", detail: "Unknown thinking level '\(rawLevel)'")
            }
            return .event(.thinkingLevelChanged(level: level))
        case "compaction_start":
            let reason = try object.requiredCompactionReason("reason")
            return .event(.compactionStart(reason: reason))
        case "compaction_end":
            let reason = try object.requiredCompactionReason("reason")
            let result = object["result"].flatMap { $0.isNull ? nil : $0 }
            let aborted = try object.requiredBool("aborted")
            let willRetry = try object.requiredBool("willRetry")
            let errorMessage = try object.optionalString("errorMessage")
            return .event(.compactionEnd(
                reason: reason,
                result: result,
                aborted: aborted,
                willRetry: willRetry,
                errorMessage: errorMessage
            ))
        case "auto_retry_start":
            return .event(.autoRetryStart(
                attempt: try object.requiredInt("attempt"),
                maxAttempts: try object.requiredInt("maxAttempts"),
                delayMs: try object.requiredDouble("delayMs"),
                errorMessage: try object.requiredString("errorMessage")
            ))
        case "auto_retry_end":
            return .event(.autoRetryEnd(
                success: try object.requiredBool("success"),
                attempt: try object.requiredInt("attempt"),
                finalError: try object.optionalString("finalError")
            ))
        case "summarization_retry_scheduled":
            return .event(.summarizationRetryScheduled(
                attempt: try object.requiredInt("attempt"),
                maxAttempts: try object.requiredInt("maxAttempts"),
                delayMs: try object.requiredDouble("delayMs"),
                errorMessage: try object.requiredString("errorMessage")
            ))
        case "summarization_retry_attempt_start":
            let rawSource = try object.requiredString("source")
            let source: SummarizationRetrySource
            switch rawSource {
            case "branchSummary":
                source = .branchSummary
            case "compaction":
                source = .compaction(reason: try object.requiredCompactionReason("reason"))
            default:
                throw PiRPCDecodeError.invalidField(name: "source", detail: "Unknown source '\(rawSource)'")
            }
            return .event(.summarizationRetryAttemptStart(source: source))
        case "summarization_retry_finished":
            return .event(.summarizationRetryFinished)
        case "bash_execution_update":
            return .event(.bashExecutionUpdate(
                id: try object.optionalString("id"),
                delta: try object.requiredString("delta")
            ))
        case "extension_error":
            return .event(.extensionError(
                extensionPath: try object.requiredString("extensionPath"),
                event: try object.requiredString("event"),
                error: try object.requiredString("error")
            ))
        default:
            return .unknownInformational(type: recordType)
        }
    }

    private static func decodeResponse(from object: [String: JSONValue]) throws -> PiRPCResponse {
        let id = try object.optionalString("id")
        let command = try object.optionalString("command")
        let success = try object.requiredBool("success")
        let data = object["data"].flatMap { $0.isNull ? nil : $0 }
        let error = try object.optionalString("error")
        return PiRPCResponse(id: id, command: command, success: success, data: data, error: error)
    }

    private static func decodeAssistantMessageEvent(from object: [String: JSONValue]) throws -> AssistantMessageEvent {
        let type = try object.requiredString("type")
        switch type {
        case "start":
            return .start
        case "text_start":
            return .textStart(contentIndex: try object.requiredInt("contentIndex"))
        case "text_delta":
            return .textDelta(
                contentIndex: try object.requiredInt("contentIndex"),
                delta: try object.requiredString("delta")
            )
        case "text_end":
            return .textEnd(
                contentIndex: try object.requiredInt("contentIndex"),
                content: try object.requiredString("content")
            )
        case "thinking_start":
            return .thinkingStart(contentIndex: try object.requiredInt("contentIndex"))
        case "thinking_delta":
            return .thinkingDelta(
                contentIndex: try object.requiredInt("contentIndex"),
                delta: try object.requiredString("delta")
            )
        case "thinking_end":
            return .thinkingEnd(
                contentIndex: try object.requiredInt("contentIndex"),
                content: try object.requiredString("content")
            )
        case "toolcall_start":
            return .toolcallStart(
                contentIndex: try object.requiredInt("contentIndex"),
                id: try object.optionalString("id"),
                toolName: try object.optionalString("toolName")
            )
        case "toolcall_delta":
            return .toolcallDelta(
                contentIndex: try object.requiredInt("contentIndex"),
                delta: try object.requiredString("delta")
            )
        case "toolcall_end":
            return .toolcallEnd(
                contentIndex: try object.requiredInt("contentIndex"),
                toolCall: try object.requiredValue("toolCall")
            )
        case "done":
            return .done(
                reason: try object.requiredString("reason"),
                message: try object.requiredValue("message")
            )
        case "error":
            return .error(
                reason: try object.requiredString("reason"),
                error: try object.requiredValue("error")
            )
        default:
            throw PiRPCDecodeError.invalidField(name: "assistantMessageEvent.type", detail: "Unknown variant '\(type)'")
        }
    }
}

extension Dictionary where Key == String, Value == JSONValue {
    func requiredValue(_ key: String) throws -> JSONValue {
        guard let value = self[key] else {
            throw PiRPCDecodeError.missingField(key)
        }
        return value
    }

    func requiredString(_ key: String) throws -> String {
        guard let value = self[key] else {
            throw PiRPCDecodeError.missingField(key)
        }
        guard let string = value.stringValue else {
            throw PiRPCDecodeError.invalidField(name: key, detail: "Expected string")
        }
        return string
    }

    func optionalString(_ key: String) throws -> String? {
        guard let value = self[key], !value.isNull else {
            return nil
        }
        guard let string = value.stringValue else {
            throw PiRPCDecodeError.invalidField(name: key, detail: "Expected string or null")
        }
        return string
    }

    func requiredBool(_ key: String) throws -> Bool {
        guard let value = self[key] else {
            throw PiRPCDecodeError.missingField(key)
        }
        guard let bool = value.boolValue else {
            throw PiRPCDecodeError.invalidField(name: key, detail: "Expected boolean")
        }
        return bool
    }

    func optionalBool(_ key: String) throws -> Bool? {
        guard let value = self[key], !value.isNull else {
            return nil
        }
        guard let bool = value.boolValue else {
            throw PiRPCDecodeError.invalidField(name: key, detail: "Expected boolean or null")
        }
        return bool
    }

    func requiredInt(_ key: String) throws -> Int {
        guard let value = self[key] else {
            throw PiRPCDecodeError.missingField(key)
        }
        guard let int = value.intValue else {
            throw PiRPCDecodeError.invalidField(name: key, detail: "Expected integer")
        }
        return int
    }

    func requiredDouble(_ key: String) throws -> Double {
        guard let value = self[key] else {
            throw PiRPCDecodeError.missingField(key)
        }
        guard let double = value.doubleValue else {
            throw PiRPCDecodeError.invalidField(name: key, detail: "Expected number")
        }
        return double
    }

    func optionalDouble(_ key: String) throws -> Double? {
        guard let value = self[key], !value.isNull else {
            return nil
        }
        guard let double = value.doubleValue else {
            throw PiRPCDecodeError.invalidField(name: key, detail: "Expected number or null")
        }
        return double
    }

    func requiredArray(_ key: String) throws -> [JSONValue] {
        guard let value = self[key] else {
            throw PiRPCDecodeError.missingField(key)
        }
        guard let array = value.arrayValue else {
            throw PiRPCDecodeError.invalidField(name: key, detail: "Expected array")
        }
        return array
    }

    func requiredStringArray(_ key: String) throws -> [String] {
        let array = try requiredArray(key)
        return try array.map { item in
            guard let string = item.stringValue else {
                throw PiRPCDecodeError.invalidField(name: key, detail: "Expected array of strings")
            }
            return string
        }
    }

    func optionalStringArray(_ key: String) throws -> [String]? {
        guard let value = self[key], !value.isNull else {
            return nil
        }
        guard let array = value.arrayValue else {
            throw PiRPCDecodeError.invalidField(name: key, detail: "Expected array of strings or null")
        }
        return try array.map { item in
            guard let string = item.stringValue else {
                throw PiRPCDecodeError.invalidField(name: key, detail: "Expected array of strings")
            }
            return string
        }
    }

    func requiredObject(_ key: String) throws -> [String: JSONValue] {
        guard let value = self[key] else {
            throw PiRPCDecodeError.missingField(key)
        }
        guard let object = value.objectValue else {
            throw PiRPCDecodeError.invalidField(name: key, detail: "Expected object")
        }
        return object
    }

    func requiredCompactionReason(_ key: String) throws -> CompactionReason {
        let raw = try requiredString(key)
        guard let reason = CompactionReason(rawValue: raw) else {
            throw PiRPCDecodeError.invalidField(name: key, detail: "Unknown compaction reason '\(raw)'")
        }
        return reason
    }
}
