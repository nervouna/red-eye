import Foundation

public struct CommandOutput: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum CommandRunnerError: Error, Equatable, Sendable {
    case executableNotFound(String)
    case executionFailed(String)
}

public protocol PullRequestCommandRunning: Sendable {
    func run(executableName: String, arguments: [String], workingDirectory: String) async throws -> CommandOutput
}

public struct SystemPullRequestCommandRunner: PullRequestCommandRunning {
    private let searchPaths: [String]

    public init(searchPaths: [String]? = nil) {
        if let searchPaths {
            self.searchPaths = searchPaths
        } else {
            let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
            let envEntries = envPath.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
            let standard = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            var seen = Set<String>()
            self.searchPaths = (envEntries + standard).filter { seen.insert($0).inserted }
        }
    }

    public func run(executableName: String, arguments: [String], workingDirectory: String) async throws -> CommandOutput {
        guard let executableURL = findExecutable(named: executableName) else {
            throw CommandRunnerError.executableNotFound(executableName)
        }
        let cwd = URL(fileURLWithPath: workingDirectory, isDirectory: true)
        let output = try await CancellableSubprocess.run(
            executableURL: executableURL,
            arguments: arguments,
            currentDirectoryURL: cwd,
            environment: ["GH_PROMPT_DISABLED": "1", "NO_COLOR": "1"]
        )
        return CommandOutput(exitCode: output.exitCode, stdout: output.stdout, stderr: output.stderr)
    }

    private func findExecutable(named name: String) -> URL? {
        let manager = FileManager.default
        for directory in searchPaths where directory.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true).appending(path: name)
            if manager.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}

public enum PullRequestState: String, Equatable, Hashable, Sendable, Codable {
    case open = "OPEN"
    case closed = "CLOSED"
    case merged = "MERGED"
    case draft = "DRAFT"
}

public struct PullRequestSummary: Equatable, Hashable, Sendable, Identifiable {
    public var id: Int { number }
    public let number: Int
    public let title: String
    public let state: PullRequestState
    public let isDraft: Bool
    public let baseRefName: String
    public let headRefName: String
    public let url: URL?
    public let updatedAt: Date?

    public init(
        number: Int,
        title: String,
        state: PullRequestState,
        isDraft: Bool,
        baseRefName: String,
        headRefName: String,
        url: URL?,
        updatedAt: Date?
    ) {
        self.number = number
        self.title = title
        self.state = state
        self.isDraft = isDraft
        self.baseRefName = baseRefName
        self.headRefName = headRefName
        self.url = url
        self.updatedAt = updatedAt
    }
}

public struct PullRequestLookupResult: Equatable, Sendable {
    public let context: WorkspaceLookupContext
    public let host: String
    public let branch: String
    public let repositoryURL: URL?
    public let pullRequests: [PullRequestSummary]
    public let checkedAt: Date

    public init(
        context: WorkspaceLookupContext,
        host: String,
        branch: String,
        repositoryURL: URL?,
        pullRequests: [PullRequestSummary],
        checkedAt: Date
    ) {
        self.context = context
        self.host = host
        self.branch = branch
        self.repositoryURL = repositoryURL
        self.pullRequests = pullRequests
        self.checkedAt = checkedAt
    }
}

public enum PullRequestLookupState: Equatable, Sendable {
    case notChecked
    case loaded(PullRequestLookupResult)
    case noMatch(host: String, checkedAt: Date)
    case offline(String)
    case signInRequired(String)
    case missingClient
    case noSupportedRemoteOrBranch(String)
}

public struct PullRequestLookupResponse: Equatable, Sendable {
    public let context: WorkspaceLookupContext
    public let state: PullRequestLookupState

    public init(context: WorkspaceLookupContext, state: PullRequestLookupState) {
        self.context = context
        self.state = state
    }
}

public actor PullRequestService {
    private struct CacheKey: Hashable, Sendable {
        let canonicalRepoPath: String
        let branch: String
    }

    private struct RawPullRequest: Decodable {
        let number: Int
        let title: String
        let state: String
        let isDraft: Bool
        let baseRefName: String
        let headRefName: String
        let url: String
        let updatedAt: String?
    }

    private let commandRunner: any PullRequestCommandRunning
    private let now: @Sendable () -> Date
    private var cache: [CacheKey: PullRequestLookupState] = [:]

    public init(
        commandRunner: any PullRequestCommandRunning = SystemPullRequestCommandRunner(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.commandRunner = commandRunner
        self.now = now
    }

    public func cachedState(canonicalRepoPath: String, branch: String) -> PullRequestLookupState {
        cache[CacheKey(canonicalRepoPath: canonicalRepoPath, branch: branch)] ?? .notChecked
    }

    public func clearCache() {
        cache.removeAll()
    }

    public func lookupPullRequests(
        context: WorkspaceLookupContext,
        canonicalRepoPath: String,
        remoteURL: SafeRemoteURL?,
        branch: GitBranchState?,
        forceRefresh: Bool = false
    ) async throws -> PullRequestLookupResponse {
        try Task.checkCancellation()

        guard let remoteURL else {
            return PullRequestLookupResponse(
                context: context,
                state: .noSupportedRemoteOrBranch("No supported repository remote configured.")
            )
        }

        guard case let .branch(branchName) = branch, !branchName.isEmpty else {
            return PullRequestLookupResponse(
                context: context,
                state: .noSupportedRemoteOrBranch("Detached HEAD has no branch for pull request lookup.")
            )
        }

        let cacheKey = CacheKey(canonicalRepoPath: canonicalRepoPath, branch: branchName)
        if !forceRefresh, let cached = cache[cacheKey] {
            if case let .loaded(result) = cached {
                let rebound = PullRequestLookupResult(
                    context: context,
                    host: result.host,
                    branch: result.branch,
                    repositoryURL: result.repositoryURL,
                    pullRequests: result.pullRequests,
                    checkedAt: result.checkedAt
                )
                return PullRequestLookupResponse(context: context, state: .loaded(rebound))
            }
            return PullRequestLookupResponse(context: context, state: cached)
        }

        let repoSpecifier = Self.repoSpecifier(for: remoteURL)
        let output: CommandOutput
        do {
            output = try await commandRunner.run(
                executableName: "gh",
                arguments: [
                    "pr",
                    "list",
                    "--repo",
                    repoSpecifier,
                    "--head",
                    branchName,
                    "--state",
                    "all",
                    "--json",
                    "number,title,state,isDraft,baseRefName,headRefName,url,updatedAt"
                ],
                workingDirectory: canonicalRepoPath
            )
        } catch let error as CommandRunnerError {
            switch error {
            case .executableNotFound:
                return PullRequestLookupResponse(context: context, state: .missingClient)
            case let .executionFailed(reason):
                return PullRequestLookupResponse(
                    context: context,
                    state: .offline(SafeRemoteURL.redactCredentials(in: reason))
                )
            }
        }

        try Task.checkCancellation()

        if output.exitCode != 0 {
            let errorState = classifyCLIError(output.stderr)
            return PullRequestLookupResponse(context: context, state: errorState)
        }

        let checkedAt = now()
        let decoded: [RawPullRequest]
        do {
            decoded = try JSONDecoder().decode([RawPullRequest].self, from: Data(output.stdout.utf8))
        } catch {
            return PullRequestLookupResponse(
                context: context,
                state: .offline("Could not parse pull request response from gh.")
            )
        }

        if decoded.isEmpty {
            let noMatch = PullRequestLookupState.noMatch(host: remoteURL.host, checkedAt: checkedAt)
            cache[cacheKey] = noMatch
            return PullRequestLookupResponse(context: context, state: noMatch)
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        let summaries = decoded.map { raw in
            let parsedState: PullRequestState
            if raw.isDraft && raw.state.uppercased() == "OPEN" {
                parsedState = .draft
            } else {
                parsedState = PullRequestState(rawValue: raw.state.uppercased()) ?? .open
            }
            let updatedAt = raw.updatedAt.flatMap { formatter.date(from: $0) }
            return PullRequestSummary(
                number: raw.number,
                title: raw.title,
                state: parsedState,
                isDraft: raw.isDraft,
                baseRefName: raw.baseRefName,
                headRefName: raw.headRefName,
                url: SafeRemoteURL.sanitizeBrowserURL(raw.url),
                updatedAt: updatedAt
            )
        }

        let result = PullRequestLookupResult(
            context: context,
            host: remoteURL.host,
            branch: branchName,
            repositoryURL: remoteURL.repositoryURL,
            pullRequests: summaries,
            checkedAt: checkedAt
        )
        let loadedState = PullRequestLookupState.loaded(result)
        cache[cacheKey] = loadedState
        return PullRequestLookupResponse(context: context, state: loadedState)
    }

    private static func repoSpecifier(for remoteURL: SafeRemoteURL) -> String {
        if remoteURL.host == "github.com" {
            return remoteURL.repositoryPath
        }
        return remoteURL.displayHostAndRepo
    }

    private func classifyCLIError(_ stderr: String) -> PullRequestLookupState {
        let trimmed = SafeRemoteURL.redactCredentials(in: stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        let lowered = trimmed.lowercased()

        if lowered.contains("gh auth login")
            || lowered.contains("not logged into any github hosts")
            || lowered.contains("authentication")
            || lowered.contains("http 401")
            || lowered.contains("no oauth token")
            || lowered.contains("gh_token") {
            return .signInRequired(trimmed.isEmpty ? "GitHub CLI authentication required." : trimmed)
        }

        if lowered.contains("none of the git remotes")
            || lowered.contains("could not determine base repo")
            || lowered.contains("not a git repository")
            || lowered.contains("no git remotes") {
            return .noSupportedRemoteOrBranch(trimmed.isEmpty ? "No supported GitHub remote found." : trimmed)
        }

        return .offline(trimmed.isEmpty ? "Pull request lookup failed." : trimmed)
    }
}
