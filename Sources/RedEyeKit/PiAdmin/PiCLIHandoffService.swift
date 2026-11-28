import Foundation

public enum PiCLIBuildError: Error, Equatable, Sendable {
    case forbiddenSecretOperation(String)
    case emptyArgument(String)
}

public enum PiCLIUpdateTarget: Sendable, Equatable {
    case all
    case selfPi
    case extensions
    case models
    case package(String)
}

public enum PiCLIOperation: Sendable, Equatable {
    case authCheck(provider: String? = nil, model: String? = nil)
    case list
    case install(source: String, local: Bool = false)
    case remove(source: String, local: Bool = false)
    case update(target: PiCLIUpdateTarget = .all, force: Bool = false)
    case mcpList
    case help
}

public enum TerminalHandoffOperation: Sendable, Equatable, Hashable {
    case open
    case login
    case logout
    case configuration
    case packages
    case install(source: String)
    case remove(source: String)
    case update
    case forkWorkspace(source: URL)
    case help
    case importSession
    case share
    case bug
    case tree
    case mcpManager
    case llamaManager
    case trust
    case reload
    case oversizedHistory(reason: String? = nil)

    public var slashCommand: String? {
        switch self {
        case .open, .configuration, .packages, .install, .remove, .update, .forkWorkspace, .help:
            return nil
        case .login:
            return "/login"
        case .logout:
            return "/logout"
        case .importSession:
            return "/import"
        case .share:
            return "/share"
        case .bug:
            return "/bug"
        case .tree:
            return "/tree"
        case .mcpManager:
            return "/mcp"
        case .llamaManager:
            return "/llama"
        case .trust:
            return "/trust"
        case .reload:
            return "/reload"
        case .oversizedHistory:
            return nil
        }
    }

    public var canMutateSessionFile: Bool {
        switch self {
        case .open, .tree, .importSession, .reload, .oversizedHistory:
            return true
        default:
            return false
        }
    }
}

public struct TerminalHandoffPlan: Sendable, Equatable {
    public let operation: TerminalHandoffOperation
    public let workingDirectory: URL
    public let sessionFile: URL?
    public let executablePath: String
    public let arguments: [String]
    public let commandDisplay: String
    public let requiresClosingGUIWriter: Bool
    public let warnings: [String]

    public init(
        operation: TerminalHandoffOperation,
        workingDirectory: URL,
        sessionFile: URL?,
        executablePath: String,
        arguments: [String],
        commandDisplay: String,
        requiresClosingGUIWriter: Bool,
        warnings: [String]
    ) {
        self.operation = operation
        self.workingDirectory = workingDirectory
        self.sessionFile = sessionFile
        self.executablePath = executablePath
        self.arguments = arguments
        self.commandDisplay = commandDisplay
        self.requiresClosingGUIWriter = requiresClosingGUIWriter
        self.warnings = warnings
    }
}

public struct PiCLIHandoffService: Sendable {
    public init() {}

    public func buildArguments(for operation: PiCLIOperation) throws -> [String] {
        let arguments: [String]
        switch operation {
        case let .authCheck(provider, model):
            var args = ["auth", "check", "--json", "--no-refresh"]
            if let provider {
                let trimmed = provider.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw PiCLIBuildError.emptyArgument("provider")
                }
                args.append(contentsOf: ["--provider", trimmed])
            }
            if let model {
                let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw PiCLIBuildError.emptyArgument("model")
                }
                args.append(contentsOf: ["--model", trimmed])
            }
            arguments = args

        case .list:
            arguments = ["list"]

        case let .install(source, local):
            let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PiCLIBuildError.emptyArgument("source")
            }
            var args = ["install", trimmed]
            if local {
                args.append("--local")
            }
            arguments = args

        case let .remove(source, local):
            let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PiCLIBuildError.emptyArgument("source")
            }
            var args = ["remove", trimmed]
            if local {
                args.append("--local")
            }
            arguments = args

        case let .update(target, force):
            var args = ["update"]
            switch target {
            case .all:
                args.append("--all")
            case .selfPi:
                args.append("--self")
            case .extensions:
                args.append("--extensions")
            case .models:
                args.append("--models")
            case let .package(source):
                let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw PiCLIBuildError.emptyArgument("package")
                }
                args.append(trimmed)
            }
            if force {
                args.append("--force")
            }
            arguments = args

        case .mcpList:
            arguments = ["mcp", "list", "--json"]

        case .help:
            arguments = ["--help"]
        }

        return try validateRawArguments(arguments)
    }

    @discardableResult
    public func validateRawArguments(_ arguments: [String]) throws -> [String] {
        for arg in arguments {
            let lower = arg.lowercased()
            if lower == "--credentials" || lower.hasPrefix("--credentials=") {
                throw PiCLIBuildError.forbiddenSecretOperation(arg)
            }
            if lower == "print-api-key" || lower == "print-bearer-token" {
                throw PiCLIBuildError.forbiddenSecretOperation(arg)
            }
            if lower == "--api-key" || lower.hasPrefix("--api-key=") {
                throw PiCLIBuildError.forbiddenSecretOperation(arg)
            }
            if lower == "--min-expiry" || lower.hasPrefix("--min-expiry=") {
                throw PiCLIBuildError.forbiddenSecretOperation(arg)
            }
        }
        return arguments
    }

    public func buildTerminalHandoff(
        operation: TerminalHandoffOperation,
        workingDirectory: URL,
        sessionFile: URL?,
        executablePath: String = "pi"
    ) -> TerminalHandoffPlan {
        var arguments: [String] = []
        switch operation {
        case .configuration: arguments = ["config"]
        case .packages: arguments = ["list"]
        case let .install(source): arguments = ["install", source]
        case let .remove(source): arguments = ["remove", source]
        case .update: arguments = ["update"]
        case let .forkWorkspace(source): arguments = ["--fork", source.path]
        case .help: arguments = ["--help"]
        default:
            if let sessionFile { arguments = ["--session", sessionFile.path] }
            else { arguments = ["--no-session"] }
        }

        var warnings: [String] = []
        if sessionFile == nil {
            warnings.append("This session is ephemeral and has no disk file to transfer to Terminal.")
        }

        switch operation {
        case .share:
            warnings.append("Sharing may upload session content to an external service.")
        case .bug:
            warnings.append("Bug reports may include transcript or diagnostic data if selected.")
        case .trust:
            warnings.append("Saving project trust affects future resource loading in this workspace.")
        case let .oversizedHistory(reason):
            if let reason, !reason.isEmpty {
                warnings.append(reason)
            } else {
                warnings.append("History exceeds GUI export/display limits; continuing in Terminal.")
            }
        case .install:
            warnings.append("Installing a package can load executable code. Run this command only for a source you trust.")
        default:
            break
        }

        let quotedCwd = shellQuote(workingDirectory.path)
        let quotedExe = executablePath.contains("/") ? shellQuote(executablePath) : executablePath
        let quotedArgs = arguments.map(shellQuote)
        let piInvocation = ([quotedExe] + quotedArgs).joined(separator: " ")
        let commandDisplay = "cd \(quotedCwd) && \(piInvocation)"

        return TerminalHandoffPlan(
            operation: operation,
            workingDirectory: workingDirectory,
            sessionFile: sessionFile,
            executablePath: executablePath,
            arguments: arguments,
            commandDisplay: commandDisplay,
            requiresClosingGUIWriter: operation.canMutateSessionFile,
            warnings: warnings
        )
    }

    private func shellQuote(_ value: String) -> String {
        if value.isEmpty {
            return "''"
        }
        let safeCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-:@"))
        if value.unicodeScalars.allSatisfy({ safeCharacters.contains($0) }) {
            return value
        }
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }
}
