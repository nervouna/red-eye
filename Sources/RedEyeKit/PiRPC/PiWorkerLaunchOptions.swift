import Foundation

public enum PiWorkerLaunchError: Error, Equatable, Sendable {
    case missingSessionFile(URL)
    case conflictingFlag(String)
}

public struct PiWorkerLaunchOptions: Sendable {
    public enum SessionMode: Equatable, Sendable {
        case newPersistent
        case resume(sessionFile: URL)
        case ephemeral
    }

    public enum TrustOverride: Equatable, Sendable {
        case `default`
        case approve
        case noApprove
    }

    public let executableURL: URL
    public let workingDirectoryURL: URL
    public let sessionMode: SessionMode
    public let trustOverride: TrustOverride
    public let offline: Bool
    public let model: String?
    public let provider: String?
    public let thinking: ThinkingLevel?
    public let extraFlags: [String]
    public let maxRecordBytes: Int
    public let maxStderrLineBytes: Int
    public let outboundQueueLimit: Int
    public let inboundEventBufferLimit: Int

    public init(
        executableURL: URL,
        workingDirectoryURL: URL,
        sessionMode: SessionMode = .newPersistent,
        trustOverride: TrustOverride = .default,
        offline: Bool = false,
        model: String? = nil,
        provider: String? = nil,
        thinking: ThinkingLevel? = nil,
        extraFlags: [String] = [],
        maxRecordBytes: Int = JSONLFramer.defaultMaxRecordBytes,
        maxStderrLineBytes: Int = 16_384,
        outboundQueueLimit: Int = 32,
        inboundEventBufferLimit: Int = 1024
    ) {
        self.executableURL = executableURL
        self.workingDirectoryURL = workingDirectoryURL
        self.sessionMode = sessionMode
        self.trustOverride = trustOverride
        self.offline = offline
        self.model = model
        self.provider = provider
        self.thinking = thinking
        self.extraFlags = extraFlags
        self.maxRecordBytes = min(Int.max - 1, max(1, maxRecordBytes))
        self.maxStderrLineBytes = min(self.maxRecordBytes, max(1, maxStderrLineBytes))
        self.outboundQueueLimit = max(1, outboundQueueLimit)
        self.inboundEventBufferLimit = max(1, inboundEventBufferLimit)
    }

    public var arguments: [String] {
        get throws {
            var arguments = ["--mode", "rpc"]
            switch sessionMode {
            case .newPersistent:
                break
            case let .resume(sessionFile):
                let file = sessionFile.absoluteURL.standardizedFileURL
                let isRegularFile = try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile
                guard isRegularFile == true else {
                    throw PiWorkerLaunchError.missingSessionFile(sessionFile)
                }
                arguments += ["--session", file.path]
            case .ephemeral:
                arguments.append("--no-session")
            }
            switch trustOverride {
            case .default: break
            case .approve: arguments.append("--approve")
            case .noApprove: arguments.append("--no-approve")
            }
            if offline { arguments.append("--offline") }
            if let model { arguments += ["--model", model] }
            if let provider { arguments += ["--provider", provider] }
            if let thinking { arguments += ["--thinking", thinking.rawValue] }
            for argument in extraFlags {
                let flag = argument.prefix { $0 != "=" }
                if Self.hostFlags.contains(flag) {
                    throw PiWorkerLaunchError.conflictingFlag(argument)
                }
            }
            return arguments + extraFlags
        }
    }

    private static let hostFlags: Set<Substring> = [
        "--", "--mode", "--print", "-p", "--export", "--list-models", "--help", "-h", "--version", "-v",
        "--continue", "-c", "--resume", "-r", "--session", "--session-id", "--fork", "--no-session",
        "--approve", "--no-approve"
    ]
}
