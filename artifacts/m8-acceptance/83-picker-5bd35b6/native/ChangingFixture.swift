import Foundation
@testable import RedEyeKit

actor ScriptedSessionWorker: PiRPCWorkerClient {
    nonisolated let generation: WorkerGeneration
    nonisolated let events: AsyncStream<PiRPCWorkerEvent>
    nonisolated let file: URL
    private let stream: AsyncStream<PiRPCWorkerEvent>.Continuation
    private var currentFile: URL?
    private var veto = false
    private var allowsReasoning = false
    func setReasoningFixture(_ value: Bool) { allowsReasoning = value }
    private var switchOverride: URL?
    private var shouldHoldMessages = false
    private var pendingMessages: CheckedContinuation<PiRPCResponse, Error>?
    private var shouldHoldGetEntries = false
    private var pendingGetEntries: CheckedContinuation<PiRPCResponse, Error>?
    private var getEntriesWaiting: CheckedContinuation<Void, Never>?
    private(set) var didStop = false
    private(set) var wasStarted = false
    private(set) var previousWasStoppedAtLaunch = false
    private(set) var commands: [PiRPCCommand] = []
    private(set) var answers: [ExtensionUIResponse] = []

    init(generation: UInt64, file: URL) {
        self.generation = WorkerGeneration(rawValue: generation)
        self.file = file
        currentFile = file
        (events, stream) = AsyncStream.makeStream()
    }

    func started(ephemeral: Bool, previousWasStopped: Bool) {
        wasStarted = true
        previousWasStoppedAtLaunch = previousWasStopped
        if ephemeral { currentFile = nil }
    }

    func setVeto(_ veto: Bool) { self.veto = veto }
    func redirectSwitch(to file: URL?) { switchOverride = file }
    func holdMessages() { shouldHoldMessages = true }
    func holdGetEntries() { shouldHoldGetEntries = true }

    func waitForGetEntries() async {
        if pendingGetEntries != nil { return }
        await withCheckedContinuation { getEntriesWaiting = $0 }
    }

    func releaseGetEntries() {
        shouldHoldGetEntries = false
        pendingGetEntries?.resume(returning: currentEntries)
        pendingGetEntries = nil
    }

    func releaseMessages() {
        shouldHoldMessages = false
        pendingMessages?.resume(returning: currentMessages)
        pendingMessages = nil
    }

    func emit(_ event: PiRPCEvent) { publish(.inbound(.event(event))) }
    func publish(_ event: PiRPCWorkerEvent) { stream.yield(event) }
    func sendExtensionUIResponse(_ response: ExtensionUIResponse) { answers.append(response) }

    func shutdown() {
        didStop = true
        pendingMessages?.resume(throwing: PiRPCWorkerError.workerStopped)
        pendingMessages = nil
        pendingGetEntries?.resume(throwing: PiRPCWorkerError.workerStopped)
        pendingGetEntries = nil
        getEntriesWaiting?.resume()
        getEntriesWaiting = nil
        publish(.terminated(exitCode: 0, unexpected: false))
        stream.finish()
    }

    func send(_ command: PiRPCCommand, timeout: Duration?) async throws -> PiRPCResponse {
        commands.append(command)
        let seed: JSONValue = .object(["id": .string("seed"), "type": .string("message"), "message": .object([
            "role": .string("user"), "content": .string("Saved turn")
        ])])
        let model: JSONValue = .object([
            "id": .string("fixture"), "provider": .string("fixture-provider"), "input": .array([.string("text")]), "reasoning": .bool(allowsReasoning)
        ])
        switch command {
        case .getState:
            return reply([
                "sessionId": .string(currentFile?.lastPathComponent ?? "ephemeral"), "sessionName": .string("Saved"),
                "model": model,
                "sessionFile": currentFile.map { .string($0.path) } ?? .null,
                "thinkingLevel": .string("off"), "isStreaming": .bool(false), "isCompacting": .bool(false),
                "autoCompactionEnabled": .bool(true), "steeringMode": .string("one-at-a-time"),
                "followUpMode": .string("one-at-a-time"), "messageCount": .number(1), "pendingMessageCount": .number(0)
            ])
        case .getEntries where shouldHoldGetEntries:
            return try await withCheckedThrowingContinuation { continuation in
                pendingGetEntries = continuation
                getEntriesWaiting?.resume()
                getEntriesWaiting = nil
            }
        case .getEntries:
            return currentEntries
        case .prompt(message: "Start delayed run", images: nil, streamingBehavior: nil):
            return reply(["disposition": .string("started")])
        case .prompt:
            return reply(["disposition": .string("handled")])
        case .getAvailableModels:
            return reply(["models": .array([model])])
        case .setModel(provider: "fixture-provider", modelId: "fixture"):
            return PiRPCResponse(success: true, data: model)
        case .cycleModel:
            return reply(["model": model, "thinkingLevel": .string("low"), "isScoped": .bool(false)])
        case .getAvailableThinkingLevels:
            return reply(["levels": .array([.string("off"), .string("low"), .string("high")])])
        case .cycleThinkingLevel:
            return reply(["level": .string("off")])
        case .clearQueue:
            return reply(["steering": .array([]), "followUp": .array([.string("queued")])])
        case .compact(customInstructions: "preserve decisions"):
            return reply(["summary": .string("Decisions"), "firstKeptEntryId": .string("seed"), "tokensBefore": .number(120)])
        case .getForkMessages:
            return reply(["messages": .array([.object(["entryId": .string("seed"), "text": .string("Fork text")])])])
        case let .switchSession(path):
            return replace(with: switchOverride ?? URL(fileURLWithPath: path))
        case .fork(entryId: "seed"):
            return replace(with: file.deletingLastPathComponent().appending(path: "fork.jsonl"), text: "Fork text")
        case .clone:
            return replace(with: file.deletingLastPathComponent().appending(path: "clone.jsonl"))
        case .newSession:
            return replace(with: file.deletingLastPathComponent().appending(path: "new.jsonl"))
        case .getMessages where shouldHoldMessages:
            return try await withCheckedThrowingContinuation { pendingMessages = $0 }
        case .getMessages:
            return currentMessages
        case .getTree:
            return reply(["tree": .array([.object(["entry": seed, "children": .array([])])]), "leafId": .string("seed")])
        case .getSessionStats:
            return reply([
                "sessionId": .string("fixture"), "userMessages": .number(1), "assistantMessages": .number(0),
                "toolCalls": .number(0), "toolResults": .number(0), "totalMessages": .number(1), "cost": .number(0),
                "contextUsage": .object(["tokens": .number(25), "contextWindow": .number(100), "percent": .number(25)]),
                "tokens": .object(["input": .number(12), "output": .number(0), "cacheRead": .number(0), "cacheWrite": .number(0), "total": .number(12)])
            ])
        case .getCommands:
            return reply(["commands": .array([.object([
                "name": .string("fixture"), "source": .string("extension"), "sourceInfo": .object([
                    "path": .string("fixture.ts"), "source": .string("local"), "scope": .string("project"), "origin": .string("top-level")
                ])
            ])])])
        case let .exportHTML(outputPath: path?):
            return reply(["path": .string(path)])
        case .setThinkingLevel(.high), .setSteeringMode(.all), .setFollowUpMode(.all), .setAutoCompaction(false),
             .setAutoRetry(false), .abortRetry, .setSessionName(name: "Renamed"):
            return PiRPCResponse(success: true)
        default:
            return PiRPCResponse(success: false, error: "Unexpected fixture command: \(command.wireType)")
        }
    }

    private var currentEntries: PiRPCResponse {
        let seed: JSONValue = .object(["id": .string("seed"), "type": .string("message"), "message": .object([
            "role": .string("user"), "content": .string("Saved turn")
        ])])
        return reply(["leafId": .string("seed"), "entries": .array([seed])])
    }

    private var currentMessages: PiRPCResponse {
        reply(["messages": .array([.object(["role": .string("user"), "content": .string("Agent context")])])])
    }

    private func replace(with file: URL, text: String? = nil) -> PiRPCResponse {
        if veto { return reply(["cancelled": .bool(true)]) }
        currentFile = file
        var result: [String: JSONValue] = ["cancelled": .bool(false)]
        if let text { result["text"] = .string(text) }
        return reply(result)
    }

    private func reply(_ fields: [String: JSONValue]) -> PiRPCResponse {
        PiRPCResponse(success: true, data: .object(fields))
    }
}
