import Foundation
@testable import RedEyeKit
import Testing

@Suite("Workspace Inspector Tests")
struct WorkspaceInspectorTests {
    // MARK: - SafeRemoteURL

    @Test("SafeRemoteURL strips embedded credentials from HTTPS remotes")
    func safeRemoteURLStripsHTTPSCredentials() {
        let remote = SafeRemoteURL(remote: "https://alice:super-secret-token@github.com/nervouna/red-eye.git")
        #expect(remote != nil)
        #expect(remote?.host == "github.com")
        #expect(remote?.owner == "nervouna")
        #expect(remote?.repository == "red-eye")
        #expect(remote?.displayHostAndRepo == "github.com/nervouna/red-eye")
        #expect(remote?.repositoryURL.absoluteString == "https://github.com/nervouna/red-eye")
        #expect(remote?.repositoryURL.user == nil)
        #expect(remote?.repositoryURL.password == nil)
        #expect(remote?.commitURL(sha: "abcdef1")?.absoluteString == "https://github.com/nervouna/red-eye/commit/abcdef1")

        let tokenOnly = SafeRemoteURL(remote: "https://ghp_secret123@github.com/nervouna/red-eye")
        #expect(tokenOnly?.repositoryURL.absoluteString == "https://github.com/nervouna/red-eye")
        #expect(tokenOnly?.repositoryURL.user == nil)
    }

    @Test("SafeRemoteURL converts SCP and ssh:// remotes to safe HTTPS URLs")
    func safeRemoteURLConvertsSSHRemotes() {
        let scp = SafeRemoteURL(remote: "git@github.com:nervouna/red-eye.git")
        #expect(scp != nil)
        #expect(scp?.host == "github.com")
        #expect(scp?.repositoryURL.absoluteString == "https://github.com/nervouna/red-eye")
        #expect(scp?.commitURL(sha: "1234567890abcdef")?.absoluteString == "https://github.com/nervouna/red-eye/commit/1234567890abcdef")

        let sshScheme = SafeRemoteURL(remote: "ssh://git@github.com:2222/nervouna/red-eye.git")
        #expect(sshScheme != nil)
        #expect(sshScheme?.host == "github.com")
        #expect(sshScheme?.repositoryURL.absoluteString == "https://github.com/nervouna/red-eye")
    }

    @Test("SafeRemoteURL rejects unsafe schemes and invalid commit SHAs")
    func safeRemoteURLRejectsUnsafeSchemes() {
        #expect(SafeRemoteURL(remote: "javascript:alert(1)") == nil)
        #expect(SafeRemoteURL(remote: "file:///tmp/repo.git") == nil)
        #expect(SafeRemoteURL(remote: "data:text/plain,hello") == nil)
        #expect(SafeRemoteURL(remote: "https://github.com/onlyowner") == nil)
        #expect(SafeRemoteURL(remote: "") == nil)

        #expect(SafeRemoteURL.sanitizeBrowserURL("javascript:alert(1)") == nil)
        #expect(SafeRemoteURL.sanitizeBrowserURL("file:///etc/passwd") == nil)
        #expect(SafeRemoteURL.sanitizeBrowserURL("ssh://git@github.com/nervouna/red-eye") == nil)
        #expect(
            SafeRemoteURL.sanitizeBrowserURL("https://user:secret@github.com/nervouna/red-eye/pull/24")?.absoluteString
                == "https://github.com/nervouna/red-eye/pull/24"
        )

        let valid = SafeRemoteURL(remote: "https://github.com/nervouna/red-eye.git")!
        #expect(valid.commitURL(sha: "../evil") == nil)
        #expect(valid.commitURL(sha: "xyz123") == nil)
        #expect(valid.commitURL(sha: "") == nil)

        let redacted = SafeRemoteURL.redactCredentials(in: "fatal: unable to access 'https://bot:tok_999@github.com/org/repo.git/'")
        #expect(!redacted.contains("tok_999"))
        #expect(!redacted.contains("bot:"))
        #expect(redacted.contains("https://github.com/org/repo.git/"))
    }

    // MARK: - GitCommitsService

    @Test("GitCommitsService returns notAGitRepository for non-repo directory")
    func gitCommitsNotARepository() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let context = WorkspaceLookupContext(sessionHandle: SessionHandle(), directoryPath: dir.path)
        let service = GitCommitsService()
        let result = try await service.loadCommits(context: context)

        #expect(result.context == context)
        #expect(result.state == .notAGitRepository)
    }

    @Test("GitCommitsService returns noCommitsYet for newly initialized repo")
    func gitCommitsEmptyRepository() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try await runGit(["init", "-b", "main"], in: dir)

        let context = WorkspaceLookupContext(sessionHandle: SessionHandle(), directoryPath: dir.path)
        let service = GitCommitsService()
        let result = try await service.loadCommits(context: context)

        #expect(result.context == context)
        #expect(result.state == .noCommitsYet)
    }

    @Test("GitCommitsService loads bounded commits, supports Load More, and detects detached HEAD")
    func gitCommitsBoundedAndDetachedHead() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try await runGit(["init", "-b", "main"], in: dir)
        try await runGit(["config", "user.name", "Red Eye Tester"], in: dir)
        try await runGit(["config", "user.email", "tester@example.com"], in: dir)
        try await runGit(["remote", "add", "origin", "https://user:secret@github.com/nervouna/red-eye.git"], in: dir)

        for index in 1...15 {
            let fileURL = dir.appending(path: "file-\(index).txt")
            try "content \(index)\n".write(to: fileURL, atomically: true, encoding: .utf8)
            try await runGit(["add", "file-\(index).txt"], in: dir)
            try await runGit(["commit", "-m", "Commit \(index)"], in: dir)
        }

        let context = WorkspaceLookupContext(sessionHandle: SessionHandle(), directoryPath: dir.path)
        let service = GitCommitsService()

        let firstPage = try await service.loadCommits(context: context, limit: 10, skip: 0)
        guard case let .loaded(snapshot1) = firstPage.state else {
            Issue.record("Expected .loaded, got \(firstPage.state)")
            return
        }
        #expect(snapshot1.branch == .branch("main"))
        #expect(snapshot1.commits.count == 10)
        #expect(snapshot1.hasMoreCommits == true)
        #expect(snapshot1.commits.first?.subject == "Commit 15")
        #expect(snapshot1.commits.last?.subject == "Commit 6")
        #expect(snapshot1.remoteURL?.repositoryURL.absoluteString == "https://github.com/nervouna/red-eye")
        #expect(snapshot1.commits.first?.commitURL?.absoluteString.hasPrefix("https://github.com/nervouna/red-eye/commit/") == true)

        let secondPage = try await service.loadCommits(context: context, limit: 10, skip: 10)
        guard case let .loaded(snapshot2) = secondPage.state else {
            Issue.record("Expected .loaded on second page, got \(secondPage.state)")
            return
        }
        #expect(snapshot2.commits.count == 5)
        #expect(snapshot2.hasMoreCommits == false)
        #expect(snapshot2.commits.first?.subject == "Commit 5")
        #expect(snapshot2.commits.last?.subject == "Commit 1")

        try await runGit(["checkout", "--detach", "HEAD"], in: dir)
        let detachedPage = try await service.loadCommits(context: context, limit: 5, skip: 0)
        guard case let .loaded(detachedSnapshot) = detachedPage.state else {
            Issue.record("Expected .loaded on detached HEAD, got \(detachedPage.state)")
            return
        }
        guard case let .detached(shortSHA) = detachedSnapshot.branch else {
            Issue.record("Expected detached HEAD state, got \(detachedSnapshot.branch)")
            return
        }
        #expect(!shortSHA.isEmpty)
        #expect(detachedSnapshot.headSHA.hasPrefix(shortSHA))
    }

    @Test("GitCommitsService returns gitUnavailable when git executable is missing")
    func gitCommitsUnavailable() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let context = WorkspaceLookupContext(sessionHandle: SessionHandle(), directoryPath: dir.path)
        let service = GitCommitsService(gitExecutableURL: URL(fileURLWithPath: "/nonexistent/path/to/git"))
        let result = try await service.loadCommits(context: context)

        guard case let .gitUnavailable(reason) = result.state else {
            Issue.record("Expected .gitUnavailable, got \(result.state)")
            return
        }
        #expect(!reason.isEmpty)
    }

    @Test("GitCommitsService propagates task cancellation and terminates subprocess")
    func gitCommitsCancellation() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let scriptURL = dir.appending(path: "slow-git.sh")
        try "#!/bin/sh\nsleep 30\n".write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let context = WorkspaceLookupContext(sessionHandle: SessionHandle(), directoryPath: dir.path)
        let service = GitCommitsService(gitExecutableURL: scriptURL)

        let task = Task {
            try await service.loadCommits(context: context)
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            #expect(true)
        }
    }

    @Test("Subprocess runner drains large stdout and stderr concurrently without deadlocking")
    func subprocessLargeStdoutAndStderr() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let scriptURL = dir.appending(path: "large-output")
        let script = """
        #!/bin/sh
        python3 -c 'import sys; sys.stdout.write("O" * 163840); sys.stdout.flush(); sys.stderr.write("E" * 163840); sys.stderr.flush()'
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let runner = SystemPullRequestCommandRunner(searchPaths: [dir.path])
        let output = try await runner.run(
            executableName: "large-output",
            arguments: [],
            workingDirectory: dir.path
        )

        #expect(output.exitCode == 0)
        #expect(output.stdout.utf8.count == 163_840)
        #expect(output.stderr.utf8.count == 163_840)
    }

    // MARK: - PullRequestService

    @Test("PullRequestService passes --repo explicitly for github.com and enterprise hosts")
    func pullRequestServicePassesRepoFlag() async throws {
        let repoPath = "/tmp/fake-repo"
        let context = WorkspaceLookupContext(sessionHandle: SessionHandle(), directoryPath: repoPath)

        let githubRemote = SafeRemoteURL(remote: "https://user:secret@github.com/nervouna/red-eye.git")!
        let githubRunner = MockPRRunner(responses: [.success(CommandOutput(exitCode: 0, stdout: "[]"))])
        let githubService = PullRequestService(commandRunner: githubRunner)
        _ = try await githubService.lookupPullRequests(
            context: context,
            canonicalRepoPath: repoPath,
            remoteURL: githubRemote,
            branch: .branch("main")
        )
        let githubArgs = await githubRunner.recordedArguments.first ?? []
        #expect(githubArgs.prefix(4) == ["pr", "list", "--repo", "nervouna/red-eye"])

        let enterpriseRemote = SafeRemoteURL(remote: "git@github.enterprise.com:acme/widget.git")!
        let enterpriseRunner = MockPRRunner(responses: [.success(CommandOutput(exitCode: 0, stdout: "[]"))])
        let enterpriseService = PullRequestService(commandRunner: enterpriseRunner)
        _ = try await enterpriseService.lookupPullRequests(
            context: context,
            canonicalRepoPath: repoPath,
            remoteURL: enterpriseRemote,
            branch: .branch("feature/test")
        )
        let enterpriseArgs = await enterpriseRunner.recordedArguments.first ?? []
        #expect(enterpriseArgs.prefix(4) == ["pr", "list", "--repo", "github.enterprise.com/acme/widget"])
    }

    @Test("PullRequestService handles loaded, noMatch, and error states via mock runner")
    func pullRequestServiceStates() async throws {
        let repoPath = "/tmp/fake-repo"
        let remote = SafeRemoteURL(remote: "https://user:secret@github.com/nervouna/red-eye.git")!
        let context = WorkspaceLookupContext(sessionHandle: SessionHandle(), directoryPath: repoPath, expectedHeadSHA: "abc123")

        let initialService = PullRequestService(commandRunner: MockPRRunner(responses: []))
        let initial = await initialService.cachedState(canonicalRepoPath: repoPath, branch: "main")
        #expect(initial == .notChecked)

        let json = """
        [
          {
            "number": 24,
            "title": "Workspace Git & PR services",
            "state": "OPEN",
            "isDraft": true,
            "baseRefName": "main",
            "headRefName": "24-workspace-git-pr-services",
            "url": "https://token:secret@github.com/nervouna/red-eye/pull/24",
            "updatedAt": "2026-04-15T12:00:00Z"
          }
        ]
        """
        let loadedRunner = MockPRRunner(responses: [.success(CommandOutput(exitCode: 0, stdout: json))])
        let loadedService = PullRequestService(commandRunner: loadedRunner)
        let loadedResponse = try await loadedService.lookupPullRequests(
            context: context,
            canonicalRepoPath: repoPath,
            remoteURL: remote,
            branch: .branch("24-workspace-git-pr-services")
        )
        guard case let .loaded(loadedResult) = loadedResponse.state else {
            Issue.record("Expected .loaded, got \(loadedResponse.state)")
            return
        }
        #expect(loadedResult.host == "github.com")
        #expect(loadedResult.pullRequests.count == 1)
        #expect(loadedResult.pullRequests[0].number == 24)
        #expect(loadedResult.pullRequests[0].state == .draft)
        #expect(loadedResult.pullRequests[0].url?.absoluteString == "https://github.com/nervouna/red-eye/pull/24")
        #expect(loadedResult.pullRequests[0].url?.user == nil)

        let cachedResponse = try await loadedService.lookupPullRequests(
            context: context,
            canonicalRepoPath: repoPath,
            remoteURL: remote,
            branch: .branch("24-workspace-git-pr-services")
        )
        #expect(cachedResponse.state == loadedResponse.state)
        #expect(await loadedRunner.invocationCount == 1)

        let noMatchService = PullRequestService(commandRunner: MockPRRunner(responses: [.success(CommandOutput(exitCode: 0, stdout: "[]"))]))
        let noMatchResponse = try await noMatchService.lookupPullRequests(
            context: context,
            canonicalRepoPath: repoPath,
            remoteURL: remote,
            branch: .branch("feature/none")
        )
        guard case let .noMatch(host, _) = noMatchResponse.state else {
            Issue.record("Expected .noMatch, got \(noMatchResponse.state)")
            return
        }
        #expect(host == "github.com")

        let offlineService = PullRequestService(
            commandRunner: MockPRRunner(responses: [.success(CommandOutput(exitCode: 1, stdout: "", stderr: "error: could not resolve host: github.com"))])
        )
        let offlineResponse = try await offlineService.lookupPullRequests(
            context: context,
            canonicalRepoPath: repoPath,
            remoteURL: remote,
            branch: .branch("main")
        )
        guard case .offline = offlineResponse.state else {
            Issue.record("Expected .offline, got \(offlineResponse.state)")
            return
        }

        let authService = PullRequestService(
            commandRunner: MockPRRunner(responses: [.success(CommandOutput(exitCode: 4, stdout: "", stderr: "To get started with GitHub CLI, please run: gh auth login"))])
        )
        let authResponse = try await authService.lookupPullRequests(
            context: context,
            canonicalRepoPath: repoPath,
            remoteURL: remote,
            branch: .branch("main")
        )
        guard case .signInRequired = authResponse.state else {
            Issue.record("Expected .signInRequired, got \(authResponse.state)")
            return
        }

        let missingService = PullRequestService(
            commandRunner: MockPRRunner(responses: [.failure(CommandRunnerError.executableNotFound("gh"))])
        )
        let missingResponse = try await missingService.lookupPullRequests(
            context: context,
            canonicalRepoPath: repoPath,
            remoteURL: remote,
            branch: .branch("main")
        )
        #expect(missingResponse.state == .missingClient)

        let noRemoteResponse = try await missingService.lookupPullRequests(
            context: context,
            canonicalRepoPath: repoPath,
            remoteURL: nil,
            branch: .branch("main")
        )
        guard case .noSupportedRemoteOrBranch = noRemoteResponse.state else {
            Issue.record("Expected .noSupportedRemoteOrBranch for nil remote, got \(noRemoteResponse.state)")
            return
        }

        let detachedResponse = try await missingService.lookupPullRequests(
            context: context,
            canonicalRepoPath: repoPath,
            remoteURL: remote,
            branch: .detached(shortSHA: "abc1234")
        )
        guard case .noSupportedRemoteOrBranch = detachedResponse.state else {
            Issue.record("Expected .noSupportedRemoteOrBranch for detached HEAD, got \(detachedResponse.state)")
            return
        }
    }

    @Test("WorkspaceLookupContext rejects stale session, directory, or HEAD results")
    func staleContextRejection() {
        let sessionA = SessionHandle()
        let sessionB = SessionHandle()
        let original = WorkspaceLookupContext(sessionHandle: sessionA, directoryPath: "/tmp/repo-a", expectedHeadSHA: "1111111")

        #expect(original.matches(WorkspaceLookupContext(sessionHandle: sessionA, directoryPath: "/tmp/repo-a", expectedHeadSHA: "1111111")))
        #expect(!original.matches(WorkspaceLookupContext(sessionHandle: sessionB, directoryPath: "/tmp/repo-a", expectedHeadSHA: "1111111")))
        #expect(!original.matches(WorkspaceLookupContext(sessionHandle: sessionA, directoryPath: "/tmp/repo-b", expectedHeadSHA: "1111111")))
        #expect(!original.matches(WorkspaceLookupContext(sessionHandle: sessionA, directoryPath: "/tmp/repo-a", expectedHeadSHA: "2222222")))
    }

    @Test("WindowInspector expands workspace and context by default and reveals requested sections")
    @MainActor
    func inspectorDefaultsAndRevealSections() {
        let inspector = WindowInspector()
        #expect(inspector.sections == [.workspace, .context])

        let window = WindowState(preferencesStore: nil, sessionRegistry: SessionRegistry { _, _ in
            throw CancellationError()
        }, libraryEnvironment: [:])
        window.revealInspector(.git)
        #expect(window.presentedInspector?.sections.contains(.git) == true)
        #expect(window.inspectorScrollTarget == .git)

        window.revealInspector(.pullRequests)
        #expect(window.presentedInspector?.sections.contains(.pullRequests) == true)
        #expect(window.inspectorScrollTarget == .pullRequests)
    }

    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
        let dir = base.appending(path: "redeye-workspace-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func runGit(_ arguments: [String], in directory: URL) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}

private actor MockPRRunner: PullRequestCommandRunning {
    private var responses: [Result<CommandOutput, Error>]
    private(set) var invocationCount = 0
    private(set) var recordedArguments: [[String]] = []

    init(responses: [Result<CommandOutput, Error>]) {
        self.responses = responses
    }

    func run(executableName: String, arguments: [String], workingDirectory: String) async throws -> CommandOutput {
        invocationCount += 1
        recordedArguments.append(arguments)
        guard !responses.isEmpty else {
            return CommandOutput(exitCode: 0, stdout: "[]")
        }
        let next = responses.removeFirst()
        return try next.get()
    }
}
