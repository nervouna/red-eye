import Foundation

public struct WorkspaceLookupContext: Equatable, Hashable, Sendable {
    public let sessionHandle: SessionHandle
    public let directoryPath: String
    public let expectedHeadSHA: String?
    public let sessionID: String?

    public init(
        sessionHandle: SessionHandle,
        directoryPath: String,
        expectedHeadSHA: String? = nil,
        sessionID: String? = nil
    ) {
        self.sessionHandle = sessionHandle
        self.directoryPath = directoryPath
        self.expectedHeadSHA = expectedHeadSHA
        self.sessionID = sessionID
    }

    public func matches(_ other: WorkspaceLookupContext) -> Bool {
        guard sessionHandle == other.sessionHandle,
              directoryPath == other.directoryPath, sessionID == other.sessionID else {
            return false
        }
        if let expected = expectedHeadSHA, let otherExpected = other.expectedHeadSHA {
            return expected == otherExpected
        }
        return true
    }
}

public enum GitBranchState: Equatable, Hashable, Sendable {
    case branch(String)
    case detached(shortSHA: String)
}

public struct GitCommitSummary: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { sha }
    public let sha: String
    public let shortSHA: String
    public let subject: String
    public let authorName: String
    public let authoredAt: Date
    public let commitURL: URL?

    public init(
        sha: String,
        shortSHA: String,
        subject: String,
        authorName: String,
        authoredAt: Date,
        commitURL: URL?
    ) {
        self.sha = sha
        self.shortSHA = shortSHA
        self.subject = subject
        self.authorName = authorName
        self.authoredAt = authoredAt
        self.commitURL = commitURL
    }
}

public struct GitWorkspaceSnapshot: Equatable, Sendable {
    public let context: WorkspaceLookupContext
    public let repositoryRootPath: String
    public let branch: GitBranchState
    public let headSHA: String
    public let remoteURL: SafeRemoteURL?
    public let commits: [GitCommitSummary]
    public let hasMoreCommits: Bool

    public init(
        context: WorkspaceLookupContext,
        repositoryRootPath: String,
        branch: GitBranchState,
        headSHA: String,
        remoteURL: SafeRemoteURL?,
        commits: [GitCommitSummary],
        hasMoreCommits: Bool
    ) {
        self.context = context
        self.repositoryRootPath = repositoryRootPath
        self.branch = branch
        self.headSHA = headSHA
        self.remoteURL = remoteURL
        self.commits = commits
        self.hasMoreCommits = hasMoreCommits
    }
}

public enum GitCommitsState: Equatable, Sendable {
    case loaded(GitWorkspaceSnapshot)
    case notAGitRepository
    case noCommitsYet
    case gitUnavailable(String)
}

public struct GitCommitsLookupResult: Equatable, Sendable {
    public let context: WorkspaceLookupContext
    public let state: GitCommitsState

    public init(context: WorkspaceLookupContext, state: GitCommitsState) {
        self.context = context
        self.state = state
    }
}

public struct GitCommitsService: Sendable {
    public static let defaultLimit = 10

    private let gitExecutableURL: URL

    public init(gitExecutableURL: URL = URL(fileURLWithPath: "/usr/bin/git")) {
        self.gitExecutableURL = gitExecutableURL
    }

    public func loadCommits(
        context: WorkspaceLookupContext,
        limit: Int = GitCommitsService.defaultLimit,
        skip: Int = 0
    ) async throws -> GitCommitsLookupResult {
        try await lookup(context: context, limit: max(1, limit), skip: max(0, skip))
    }

    func loadRevision(context: WorkspaceLookupContext) async throws -> GitCommitsLookupResult {
        try await lookup(context: context, limit: nil, skip: 0)
    }

    private func lookup(context: WorkspaceLookupContext, limit: Int?, skip: Int) async throws -> GitCommitsLookupResult {
        try Task.checkCancellation()

        guard FileManager.default.isExecutableFile(atPath: gitExecutableURL.path) else {
            return GitCommitsLookupResult(
                context: context,
                state: .gitUnavailable("Git executable not found at \(gitExecutableURL.path).")
            )
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: context.directoryPath, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return GitCommitsLookupResult(context: context, state: .notAGitRepository)
        }

        let cwd = URL(fileURLWithPath: context.directoryPath, isDirectory: true)

        let topLevel = try await runGit(["rev-parse", "--show-toplevel"], in: cwd)
        if topLevel.exitCode != 0 {
            return GitCommitsLookupResult(context: context, state: classifyTopLevelFailure(topLevel.stderr))
        }
        let repoRoot = topLevel.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        let headResult = try await runGit(["rev-parse", "--verify", "HEAD"], in: cwd)
        if headResult.exitCode != 0 {
            let lowered = headResult.stderr.lowercased()
            if lowered.contains("needed a single revision")
                || lowered.contains("ambiguous argument 'head'")
                || lowered.contains("bad revision 'head'")
                || lowered.contains("does not have any commits yet") {
                return GitCommitsLookupResult(context: context, state: .noCommitsYet)
            }
            return GitCommitsLookupResult(
                context: context,
                state: .gitUnavailable(SafeRemoteURL.redactCredentials(in: headResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)))
            )
        }
        let headSHA = headResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        let branchResult = try await runGit(["symbolic-ref", "--short", "-q", "HEAD"], in: cwd)
        let branch: GitBranchState
        if branchResult.exitCode == 0 {
            let name = branchResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            branch = name.isEmpty ? .detached(shortSHA: String(headSHA.prefix(7))) : .branch(name)
        } else {
            branch = .detached(shortSHA: String(headSHA.prefix(7)))
        }

        let remoteURL = try await resolveSafeRemote(in: cwd)
        var commits: [GitCommitSummary] = []
        var hasMore = false
        if let limit {
            let logResult = try await runGit(
                ["log", "--max-count=\(limit + 1)", "--skip=\(skip)",
                 "--format=%H%x00%h%x00%s%x00%an%x00%aI%x1e", headSHA, "--"], in: cwd
            )
            if logResult.exitCode != 0 {
                let reason = SafeRemoteURL.redactCredentials(in: logResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
                return GitCommitsLookupResult(context: context, state: .gitUnavailable(reason.isEmpty ? "Git log failed." : reason))
            }
            let parsed = parseGitLog(logResult.stdout, remoteURL: remoteURL)
            hasMore = parsed.count > limit
            commits = Array(parsed.prefix(limit))
        }

        let snapshot = GitWorkspaceSnapshot(
            context: context,
            repositoryRootPath: repoRoot,
            branch: branch,
            headSHA: headSHA,
            remoteURL: remoteURL,
            commits: commits,
            hasMoreCommits: hasMore
        )
        return GitCommitsLookupResult(context: context, state: .loaded(snapshot))
    }

    private func resolveSafeRemote(in cwd: URL) async throws -> SafeRemoteURL? {
        let originResult = try await runGit(["remote", "get-url", "origin"], in: cwd)
        if originResult.exitCode == 0 {
            return SafeRemoteURL(remote: originResult.stdout)
        }
        let listResult = try await runGit(["remote"], in: cwd)
        guard listResult.exitCode == 0,
              let firstRemote = listResult.stdout
                .split(whereSeparator: \.isNewline)
                .map({ String($0).trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !$0.isEmpty }) else {
            return nil
        }
        let fallbackResult = try await runGit(["remote", "get-url", firstRemote], in: cwd)
        guard fallbackResult.exitCode == 0 else {
            return nil
        }
        return SafeRemoteURL(remote: fallbackResult.stdout)
    }

    private func classifyTopLevelFailure(_ stderr: String) -> GitCommitsState {
        let trimmed = SafeRemoteURL.redactCredentials(in: stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        let lowered = trimmed.lowercased()
        if lowered.contains("not a git repository") { return .notAGitRepository }
        return .gitUnavailable(trimmed)
    }

    private func parseGitLog(_ raw: String, remoteURL: SafeRemoteURL?) -> [GitCommitSummary] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        let records = raw.split(separator: "\u{1e}")
        var commits: [GitCommitSummary] = []
        commits.reserveCapacity(records.count)

        for record in records {
            let trimmedRecord = String(record).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedRecord.isEmpty else { continue }
            let fields = trimmedRecord.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 5 else { continue }

            let sha = fields[0]
            let shortSHA = fields[1]
            let subject = fields[2]
            let authorName = fields[3]
            let authoredAt = formatter.date(from: fields[4]) ?? Date(timeIntervalSince1970: 0)
            let commitURL = remoteURL?.commitURL(sha: sha)

            commits.append(
                GitCommitSummary(
                    sha: sha,
                    shortSHA: shortSHA,
                    subject: subject,
                    authorName: authorName,
                    authoredAt: authoredAt,
                    commitURL: commitURL
                )
            )
        }

        return commits
    }

    private func runGit(_ arguments: [String], in directory: URL) async throws -> SubprocessOutput {
        try await CancellableSubprocess.run(
            executableURL: gitExecutableURL,
            arguments: arguments,
            currentDirectoryURL: directory,
            environment: ["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"]
        )
    }
}

struct SubprocessOutput: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

enum CancellableSubprocess {
    private final class ProcessController: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func attach(_ process: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled {
                return false
            }
            self.process = process
            return true
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let active = process
            lock.unlock()
            if let active, active.isRunning {
                active.terminate()
            }
        }

        var wasCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
    }

    private final class OutputBox: @unchecked Sendable {
        private let lock = NSLock()
        private var exitCode: Int32 = 0
        private var stdoutData = Data()
        private var stderrData = Data()

        func setExitCode(_ code: Int32) {
            lock.lock()
            exitCode = code
            lock.unlock()
        }

        func setStdout(_ data: Data) {
            lock.lock()
            stdoutData = data
            lock.unlock()
        }

        func setStderr(_ data: Data) {
            lock.lock()
            stderrData = data
            lock.unlock()
        }

        func snapshot() -> (exitCode: Int32, stdoutData: Data, stderrData: Data) {
            lock.lock()
            defer { lock.unlock() }
            return (exitCode, stdoutData, stderrData)
        }
    }

    static func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL,
        environment: [String: String]? = nil
    ) async throws -> SubprocessOutput {
        try Task.checkCancellation()

        let controller = ProcessController()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()

                process.executableURL = executableURL
                process.arguments = arguments
                process.currentDirectoryURL = currentDirectoryURL
                if let environment {
                    var merged = ProcessInfo.processInfo.environment
                    for (key, value) in environment {
                        merged[key] = value
                    }
                    process.environment = merged
                }
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                guard controller.attach(process) else {
                    closePipes(stdoutPipe, stderrPipe)
                    continuation.resume(throwing: CancellationError())
                    return
                }

                let group = DispatchGroup()
                let outputBox = OutputBox()

                group.enter()
                process.terminationHandler = { terminated in
                    outputBox.setExitCode(terminated.terminationStatus)
                    group.leave()
                }

                do {
                    try process.run()
                } catch {
                    group.leave()
                    closePipes(stdoutPipe, stderrPipe)
                    if controller.wasCancelled || Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }

                let readQueue = DispatchQueue.global(qos: .userInitiated)

                group.enter()
                readQueue.async {
                    let data = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
                    try? stdoutPipe.fileHandleForReading.close()
                    outputBox.setStdout(data)
                    group.leave()
                }

                group.enter()
                readQueue.async {
                    let data = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                    try? stderrPipe.fileHandleForReading.close()
                    outputBox.setStderr(data)
                    group.leave()
                }

                if controller.wasCancelled && process.isRunning {
                    process.terminate()
                }

                group.notify(queue: readQueue) {
                    if controller.wasCancelled || Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    let result = outputBox.snapshot()
                    let stdout = String(data: result.stdoutData, encoding: .utf8) ?? ""
                    let stderr = String(data: result.stderrData, encoding: .utf8) ?? ""
                    continuation.resume(
                        returning: SubprocessOutput(
                            exitCode: result.exitCode,
                            stdout: stdout,
                            stderr: stderr
                        )
                    )
                }
            }
        } onCancel: {
            controller.cancel()
        }
    }

    private static func closePipes(_ stdoutPipe: Pipe, _ stderrPipe: Pipe) {
        try? stdoutPipe.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForWriting.close()
    }
}
