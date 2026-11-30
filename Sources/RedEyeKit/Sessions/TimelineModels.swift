import Foundation

public enum TimelineRowIdentity: Hashable, Equatable, Sendable {
    case entry(String)
    case stream(String)
    case local(String)
}

public enum TimelineRole: String, Equatable, Hashable, Sendable {
    case system
    case user
    case assistant
    case toolResult
    case bashExecution
    case custom
    case branchSummary
    case compactionSummary
    case errorBanner
}

public enum ContentBlock: Identifiable, Equatable, Hashable, Sendable {
    case text(id: String, text: String)
    case thinking(id: String, thinking: String)
    case toolCall(id: String, toolCallId: String, name: String, argumentsText: String, arguments: JSONValue?)
    case image(id: String, data: String, mimeType: String)

    public var id: String {
        switch self {
        case let .text(id, _),
             let .thinking(id, _),
             let .toolCall(id, _, _, _, _),
             let .image(id, _, _):
            id
        }
    }
}

public enum NestedToolCallStatus: String, Equatable, Hashable, Sendable {
    case ok
    case error
    case unfinished
}

public struct NestedToolCallRecord: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let arguments: JSONValue?
    public let argumentsText: String
    public let status: NestedToolCallStatus
    public let durationMs: Double?
    public let error: String?

    public init(
        id: String,
        name: String,
        arguments: JSONValue? = nil,
        argumentsText: String = "",
        status: NestedToolCallStatus,
        durationMs: Double? = nil,
        error: String? = nil
    ) {
        self.id = id
        self.name = name
        self.arguments = arguments
        self.argumentsText = argumentsText
        self.status = status
        self.durationMs = durationMs
        self.error = error
    }
}

public struct NestedToolCalls: Equatable, Hashable, Sendable {
    public let calls: [NestedToolCallRecord]
    public let complete: Bool

    public init(calls: [NestedToolCallRecord], complete: Bool = true) {
        self.calls = calls
        self.complete = complete
    }
}

public enum TimelineRowContent: Equatable, Hashable, Sendable {
    case system(text: String)
    case user(blocks: [ContentBlock])
    case assistant(blocks: [ContentBlock], isStreaming: Bool, stopReason: String?, errorMessage: String?)
    case toolResult(
        toolCallId: String,
        toolName: String,
        content: [ContentBlock],
        isError: Bool,
        details: JSONValue?,
        nestedCalls: NestedToolCalls?
    )
    case bashExecution(
        command: String,
        output: String,
        exitCode: Int?,
        cancelled: Bool,
        truncated: Bool,
        excludeFromContext: Bool
    )
    case custom(customType: String, content: String, display: Bool)
    case branchSummary(summary: String, fromId: String?)
    case compactionSummary(summary: String, tokensBefore: Int?)
    case errorBanner(message: String, isAborted: Bool)
}

public struct TimelineRow: Identifiable, Equatable, Hashable, Sendable {
    public let id: TimelineRowIdentity
    public let entryId: String?
    public let parentId: String?
    public let content: TimelineRowContent

    public init(
        id: TimelineRowIdentity,
        entryId: String? = nil,
        parentId: String? = nil,
        content: TimelineRowContent
    ) {
        self.id = id
        self.entryId = entryId
        self.parentId = parentId
        self.content = content
    }

    public var role: TimelineRole {
        switch content {
        case .system: .system
        case .user: .user
        case .assistant: .assistant
        case .toolResult: .toolResult
        case .bashExecution: .bashExecution
        case .custom: .custom
        case .branchSummary: .branchSummary
        case .compactionSummary: .compactionSummary
        case .errorBanner: .errorBanner
        }
    }
}

public struct StreamingMessageAccumulator: Equatable, Sendable {
    public let streamId: String
    public private(set) var blocksByIndex: [Int: ContentBlock]
    public private(set) var isFinalized: Bool
    public private(set) var finalizedRow: TimelineRow?

    public init(streamId: String) {
        self.streamId = streamId
        self.blocksByIndex = [:]
        self.isFinalized = false
        self.finalizedRow = nil
    }

    public mutating func apply(_ event: AssistantMessageEvent) {
        switch event {
        case .start:
            break
        case let .textStart(contentIndex):
            if blocksByIndex[contentIndex] == nil {
                blocksByIndex[contentIndex] = .text(id: "\(streamId)-block-\(contentIndex)", text: "")
            }
        case let .textDelta(contentIndex, delta):
            let existing: String
            if case let .text(_, current) = blocksByIndex[contentIndex] {
                existing = current
            } else {
                existing = ""
            }
            blocksByIndex[contentIndex] = .text(
                id: "\(streamId)-block-\(contentIndex)",
                text: existing + delta
            )
        case let .textEnd(contentIndex, content):
            blocksByIndex[contentIndex] = .text(
                id: "\(streamId)-block-\(contentIndex)",
                text: content
            )
        case let .thinkingStart(contentIndex):
            if blocksByIndex[contentIndex] == nil {
                blocksByIndex[contentIndex] = .thinking(id: "\(streamId)-block-\(contentIndex)", thinking: "")
            }
        case let .thinkingDelta(contentIndex, delta):
            let existing: String
            if case let .thinking(_, current) = blocksByIndex[contentIndex] {
                existing = current
            } else {
                existing = ""
            }
            blocksByIndex[contentIndex] = .thinking(
                id: "\(streamId)-block-\(contentIndex)",
                thinking: existing + delta
            )
        case let .thinkingEnd(contentIndex, content):
            blocksByIndex[contentIndex] = .thinking(
                id: "\(streamId)-block-\(contentIndex)",
                thinking: content
            )
        case let .toolcallStart(contentIndex, id, toolName):
            blocksByIndex[contentIndex] = .toolCall(
                id: "\(streamId)-block-\(contentIndex)",
                toolCallId: id ?? "",
                name: toolName ?? "",
                argumentsText: "",
                arguments: nil
            )
        case let .toolcallDelta(contentIndex, delta):
            let toolCallId: String
            let name: String
            let existingArgs: String
            if case let .toolCall(_, id, existingName, argsText, _) = blocksByIndex[contentIndex] {
                toolCallId = id
                name = existingName
                existingArgs = argsText
            } else {
                toolCallId = ""
                name = ""
                existingArgs = ""
            }
            blocksByIndex[contentIndex] = .toolCall(
                id: "\(streamId)-block-\(contentIndex)",
                toolCallId: toolCallId,
                name: name,
                argumentsText: existingArgs + delta,
                arguments: nil
            )
        case let .toolcallEnd(contentIndex, toolCall):
            let id = toolCall["id"]?.stringValue ?? ""
            let name = toolCall["name"]?.stringValue ?? ""
            let arguments = toolCall["arguments"]
            let argsText = arguments.flatMap(TimelineMessageParser.stringifyJSON) ?? ""
            blocksByIndex[contentIndex] = .toolCall(
                id: "\(streamId)-block-\(contentIndex)",
                toolCallId: id,
                name: name,
                argumentsText: argsText,
                arguments: arguments
            )
        case let .done(_, message):
            finalize(with: message, isStreaming: false)
        case let .error(_, errorValue):
            let messageText = errorValue["errorMessage"]?.stringValue ?? errorValue.stringValue ?? "Stream error"
            finalizedRow = TimelineRow(
                id: .stream(streamId),
                content: .assistant(
                    blocks: orderedBlocks,
                    isStreaming: false,
                    stopReason: "error",
                    errorMessage: messageText
                )
            )
            isFinalized = true
        }
    }

    public mutating func finalize(with message: JSONValue, isStreaming: Bool = false) {
        if let parsed = TimelineMessageParser.parseMessageRow(
            message: message,
            id: .stream(streamId),
            entryId: nil,
            parentId: nil,
            isStreaming: isStreaming
        ) {
            finalizedRow = parsed
        }
        isFinalized = true
    }

    public var orderedBlocks: [ContentBlock] {
        blocksByIndex
            .sorted { $0.key < $1.key }
            .map(\.value)
    }

    public var projectedRow: TimelineRow {
        if let finalizedRow {
            return finalizedRow
        }
        return TimelineRow(
            id: .stream(streamId),
            content: .assistant(
                blocks: orderedBlocks,
                isStreaming: !isFinalized,
                stopReason: nil,
                errorMessage: nil
            )
        )
    }
}

public struct StreamingOverlay: Equatable, Sendable {
    public private(set) var messages: [StreamingMessageAccumulator]
    public private(set) var nextSequence: UInt64
    public private(set) var openMessageIndex: Int?

    public init(
        messages: [StreamingMessageAccumulator] = [],
        nextSequence: UInt64 = 0,
        openMessageIndex: Int? = nil
    ) {
        self.messages = messages
        self.nextSequence = nextSequence
        self.openMessageIndex = openMessageIndex
    }

    public mutating func startMessage(generation: WorkerGeneration, message: JSONValue) {
        let streamId = "stream-\(generation.rawValue)-\(nextSequence)"
        nextSequence += 1
        var accumulator = StreamingMessageAccumulator(streamId: streamId)
        if let role = message["role"]?.stringValue, role != "assistant" {
            accumulator.finalize(with: message, isStreaming: false)
        }
        messages.append(accumulator)
        openMessageIndex = messages.count - 1
    }

    public mutating func applyAssistantUpdate(
        generation: WorkerGeneration,
        event: AssistantMessageEvent
    ) {
        let targetIndex: Int
        if let openIndex = openMessageIndex,
           messages.indices.contains(openIndex),
           !messages[openIndex].isFinalized {
            targetIndex = openIndex
        } else {
            let streamId = "stream-\(generation.rawValue)-\(nextSequence)"
            nextSequence += 1
            messages.append(StreamingMessageAccumulator(streamId: streamId))
            targetIndex = messages.count - 1
            openMessageIndex = targetIndex
        }
        messages[targetIndex].apply(event)
    }

    public mutating func endMessage(generation: WorkerGeneration, message: JSONValue) {
        let targetIndex: Int
        if let openIndex = openMessageIndex, messages.indices.contains(openIndex) {
            targetIndex = openIndex
        } else {
            let streamId = "stream-\(generation.rawValue)-\(nextSequence)"
            nextSequence += 1
            messages.append(StreamingMessageAccumulator(streamId: streamId))
            targetIndex = messages.count - 1
        }
        messages[targetIndex].finalize(with: message, isStreaming: false)
        openMessageIndex = nil
    }

    public mutating func clear() {
        messages.removeAll()
        openMessageIndex = nil
    }

    public var rows: [TimelineRow] {
        messages.map(\.projectedRow)
    }
}

public enum TimelineMessageParser {
    public static func parseMessageRow(
        message: JSONValue,
        id: TimelineRowIdentity,
        entryId: String?,
        parentId: String?,
        isStreaming: Bool = false
    ) -> TimelineRow? {
        guard let object = message.objectValue,
              let role = object["role"]?.stringValue else {
            return nil
        }

        let rowKey = entryId ?? stringId(from: id)

        switch role {
        case "system":
            let text = extractPlainText(from: object["content"])
            return TimelineRow(id: id, entryId: entryId, parentId: parentId, content: .system(text: text))

        case "user":
            let blocks = parseContentBlocks(object["content"], rowKey: rowKey)
            return TimelineRow(id: id, entryId: entryId, parentId: parentId, content: .user(blocks: blocks))

        case "assistant":
            let blocks = parseContentBlocks(object["content"], rowKey: rowKey)
            let stopReason = object["stopReason"]?.stringValue
            let errorMessage = object["errorMessage"]?.stringValue
            return TimelineRow(
                id: id,
                entryId: entryId,
                parentId: parentId,
                content: .assistant(
                    blocks: blocks,
                    isStreaming: isStreaming,
                    stopReason: stopReason,
                    errorMessage: errorMessage
                )
            )

        case "toolResult":
            let toolCallId = object["toolCallId"]?.stringValue ?? ""
            let toolName = object["toolName"]?.stringValue ?? "tool"
            let blocks = parseContentBlocks(object["content"], rowKey: rowKey)
            let isError = object["isError"]?.boolValue ?? false
            let details = object["details"].flatMap { $0.isNull ? nil : $0 }
            let nestedCalls = parseNestedCalls(object["nestedCalls"])
            return TimelineRow(
                id: id,
                entryId: entryId,
                parentId: parentId,
                content: .toolResult(
                    toolCallId: toolCallId,
                    toolName: toolName,
                    content: blocks,
                    isError: isError,
                    details: details,
                    nestedCalls: nestedCalls
                )
            )

        case "bashExecution":
            let command = object["command"]?.stringValue ?? ""
            let output = object["output"]?.stringValue ?? ""
            let exitCode = object["exitCode"]?.intValue
            let cancelled = object["cancelled"]?.boolValue ?? false
            let truncated = object["truncated"]?.boolValue ?? false
            let excludeFromContext = object["excludeFromContext"]?.boolValue ?? false
            return TimelineRow(
                id: id,
                entryId: entryId,
                parentId: parentId,
                content: .bashExecution(
                    command: command,
                    output: output,
                    exitCode: exitCode,
                    cancelled: cancelled,
                    truncated: truncated,
                    excludeFromContext: excludeFromContext
                )
            )

        case "custom":
            let display = object["display"]?.boolValue ?? true
            guard display else { return nil }
            let customType = object["customType"]?.stringValue ?? "custom"
            let text = extractPlainText(from: object["content"])
            return TimelineRow(
                id: id,
                entryId: entryId,
                parentId: parentId,
                content: .custom(customType: customType, content: text, display: display)
            )

        case "branchSummary":
            let summary = object["summary"]?.stringValue ?? ""
            let fromId = object["fromId"]?.stringValue
            return TimelineRow(
                id: id,
                entryId: entryId,
                parentId: parentId,
                content: .branchSummary(summary: summary, fromId: fromId)
            )

        case "compactionSummary":
            let summary = object["summary"]?.stringValue ?? ""
            let tokensBefore = object["tokensBefore"]?.intValue
            return TimelineRow(
                id: id,
                entryId: entryId,
                parentId: parentId,
                content: .compactionSummary(summary: summary, tokensBefore: tokensBefore)
            )

        default:
            return nil
        }
    }

    public static func parseContentBlocks(_ value: JSONValue?, rowKey: String) -> [ContentBlock] {
        guard let value else { return [] }
        if let text = value.stringValue {
            return [.text(id: "\(rowKey)-0", text: text)]
        }
        guard let array = value.arrayValue else {
            return []
        }

        var blocks: [ContentBlock] = []
        blocks.reserveCapacity(array.count)

        for (index, item) in array.enumerated() {
            guard let obj = item.objectValue,
                  let type = obj["type"]?.stringValue else {
                continue
            }
            let blockId = "\(rowKey)-\(index)"
            switch type {
            case "text":
                let text = obj["text"]?.stringValue ?? ""
                blocks.append(.text(id: blockId, text: text))
            case "thinking":
                if obj["redacted"]?.boolValue == true {
                    continue
                }
                let thinking = obj["thinking"]?.stringValue ?? ""
                blocks.append(.thinking(id: blockId, thinking: thinking))
            case "toolCall":
                let toolCallId = obj["id"]?.stringValue ?? ""
                let name = obj["name"]?.stringValue ?? ""
                let arguments = obj["arguments"].flatMap { $0.isNull ? nil : $0 }
                let argsText = arguments.flatMap(stringifyJSON) ?? ""
                blocks.append(.toolCall(
                    id: blockId,
                    toolCallId: toolCallId,
                    name: name,
                    argumentsText: argsText,
                    arguments: arguments
                ))
            case "image":
                let data = obj["data"]?.stringValue ?? ""
                let mimeType = obj["mimeType"]?.stringValue ?? "image/png"
                blocks.append(.image(id: blockId, data: data, mimeType: mimeType))
            default:
                continue
            }
        }
        return blocks
    }

    public static func extractPlainText(from value: JSONValue?) -> String {
        guard let value else { return "" }
        if let text = value.stringValue {
            return text
        }
        if let array = value.arrayValue {
            return array
                .compactMap { $0["text"]?.stringValue }
                .joined(separator: "\n")
        }
        return stringifyJSON(value) ?? ""
    }

    public static func stringifyJSON(_ value: JSONValue) -> String? {
        if let text = value.stringValue {
            return text
        }
        guard let data = try? JSONEncoder().encode(value) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func parseNestedCalls(_ value: JSONValue?) -> NestedToolCalls? {
        guard let object = value?.objectValue,
              let callsArray = object["calls"]?.arrayValue else {
            return nil
        }
        let complete = object["complete"]?.boolValue ?? true
        var calls: [NestedToolCallRecord] = []
        calls.reserveCapacity(callsArray.count)
        for item in callsArray {
            guard let record = item.objectValue,
                  let id = record["id"]?.stringValue, !id.isEmpty,
                  let name = record["name"]?.stringValue else {
                continue
            }
            let arguments = record["arguments"].flatMap { $0.isNull ? nil : $0 }
            let argumentsText = arguments.flatMap(stringifyJSON) ?? ""
            let status = record["status"]?.stringValue.flatMap(NestedToolCallStatus.init(rawValue:)) ?? .unfinished
            let durationMs = record["durationMs"]?.doubleValue
            let error = record["error"].flatMap { $0.isNull ? nil : $0.stringValue }
            calls.append(NestedToolCallRecord(
                id: id,
                name: name,
                arguments: arguments,
                argumentsText: argumentsText,
                status: status,
                durationMs: durationMs,
                error: error
            ))
        }
        return NestedToolCalls(calls: calls, complete: complete)
    }

    private static func stringId(from identity: TimelineRowIdentity) -> String {
        switch identity {
        case let .entry(id): id
        case let .stream(id): id
        case let .local(id): id
        }
    }
}
