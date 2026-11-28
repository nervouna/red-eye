import Foundation

public enum SessionRPCActionError: LocalizedError, Equatable, Sendable {
    case workerNotReady
    case sessionBusy
    case staleBinding
    case rejected(String)
    case cancelled
    case unexpectedSession

    public var errorDescription: String? {
        switch self {
        case .workerNotReady: "Start or resume the Pi worker first."
        case .sessionBusy: "Wait for the current session work to finish."
        case .staleBinding: "The Pi session changed while the command was pending."
        case let .rejected(message): message
        case .cancelled: "A Pi extension cancelled the session operation."
        case .unexpectedSession: "Pi did not confirm the requested binding. The worker was disconnected."
        }
    }
}

public struct ModelCycleResult: Decodable, Equatable, Sendable {
    public let model: JSONValue
    public let thinkingLevel: ThinkingLevel
    public let isScoped: Bool
}

public struct SessionCompactionResult: Decodable, Equatable, Sendable {
    public let summary: String
    public let firstKeptEntryId: String
    public let tokensBefore: Int
    public let estimatedTokensAfter: Int?
    public let usage: JSONValue?
    public let details: JSONValue?
}

public struct SessionTreeResult: Decodable, Equatable, Sendable {
    public let tree: [Node]
    public let leafId: String?

    public struct Node: Decodable, Equatable, Sendable {
        public let entry: JSONValue
        public let children: [Node]
        public let label: String?
        public let labelTimestamp: String?
    }
}