import AppKit
import Observation
import SwiftUI

enum InspectorSection: String, CaseIterable, Identifiable {
    case workspace = "Workspace"
    case context = "Context & Usage"
    case git = "Git Commits"
    case pullRequests = "Pull Requests"

    static let usage: InspectorSection = .context

    var id: Self { self }
}

@MainActor
@Observable
final class WindowInspector {
    typealias GitLoader = @MainActor (WorkspaceLookupContext, Int) async throws -> GitCommitsLookupResult
    typealias PRLoader = @MainActor (GitWorkspaceSnapshot) async throws -> PullRequestLookupResponse

    var sections: Set<InspectorSection> = [.workspace, .context]
    private static let commitDisplayLimit = 100

    var selectedCommit: GitCommitSummary?
    var selectedPR: PullRequestSummary?
    private(set) var git: GitCommitsState?
    private(set) var commits: [GitCommitSummary] = []
    private(set) var pullRequests: PullRequestLookupState = .notChecked
    private(set) var checkedAt: Date?
    private(set) var isLoadingGit = false
    private(set) var isLoadingPR = false

    private var context: WorkspaceLookupContext?
    @ObservationIgnored private let currentContext: (() -> WorkspaceLookupContext?)?
    @ObservationIgnored private let loadGit: GitLoader
    @ObservationIgnored private let loadPR: PRLoader?
    @ObservationIgnored private let loadRevision: @MainActor (WorkspaceLookupContext) async throws -> GitCommitsLookupResult
    @ObservationIgnored private lazy var pullRequestService = PullRequestService()
    @ObservationIgnored private var gitTask: Task<Void, Never>?
    @ObservationIgnored private var prTask: Task<Void, Never>?
    private var snapshot: GitWorkspaceSnapshot?

    init(currentContext: (() -> WorkspaceLookupContext?)? = nil, loadGit: GitLoader? = nil,
         loadRevision: (@MainActor (WorkspaceLookupContext) async throws -> GitCommitsLookupResult)? = nil,
         loadPR: PRLoader? = nil) {
        self.currentContext = currentContext
        self.loadGit = loadGit ?? { context, skip in
            try await GitCommitsService().loadCommits(context: context, skip: skip)
        }
        self.loadRevision = loadRevision ?? { context in
            try await GitCommitsService().loadRevision(context: context)
        }
        self.loadPR = loadPR
    }

    var repository: SafeRemoteURL? { snapshot?.remoteURL }
    var commitLimitReached: Bool { commits.count >= Self.commitDisplayLimit }
    var canLoadMore: Bool {
        guard case let .loaded(page) = git else { return false }
        return page.hasMoreCommits && !isLoadingGit && !commitLimitReached
    }

    func select(_ context: WorkspaceLookupContext?) {
        guard self.context != context else { return }
        cancel()
        self.context = context
        snapshot = nil
        git = nil
        commits = []
        clearPR()
        selectedCommit = nil
    }

    func cancel() {
        cancelGit()
        cancelPR()
    }

    func cancelGit() {
        gitTask?.cancel()
        gitTask = nil
        isLoadingGit = false
    }

    func cancelPR() {
        prTask?.cancel()
        prTask = nil
        isLoadingPR = false
    }

    @discardableResult
    func refreshGit(for context: WorkspaceLookupContext?, more: Bool = false) -> Task<Void, Never>? {
        select(context)
        guard let context, !more || canLoadMore else { return nil }
        cancelGit()
        let skip = more ? commits.count : 0
        let baseline = snapshot
        isLoadingGit = true
        let task = Task {
            defer {
                if accepts(context) { isLoadingGit = false }
            }
            do {
                let result = try await loadGit(context, skip)
                guard accepts(context), context.matches(result.context) else { return }
                if case let .loaded(page) = result.state {
                    let latest = try await loadRevision(context)
                    guard accepts(context), context.matches(latest.context) else { return }
                    guard case let .loaded(revision) = latest.state, Self.sameRevision(page, revision) else {
                        updateRevision(nil)
                        git = nil
                        commits = []
                        selectedCommit = nil
                        return
                    }
                }
                if skip > 0, case let .loaded(page) = result.state,
                   let baseline, Self.sameRevision(page, baseline) {
                    snapshot = page
                    git = result.state
                    commits.append(contentsOf: page.commits)
                    return
                }
                if skip > 0 {
                    refreshGit(for: context)
                    return
                }
                switch result.state {
                case let .loaded(page):
                    updateRevision(page)
                    commits = page.commits
                default:
                    updateRevision(nil)
                    commits = []
                }
                selectedCommit = nil
                git = result.state
            } catch {
                if accepts(context) { git = .gitUnavailable("") }
            }
        }
        gitTask = task
        return task
    }

    @discardableResult
    func lookupPullRequests(for context: WorkspaceLookupContext?) -> Task<Void, Never>? {
        select(context)
        guard let context else { return nil }
        cancelPR()
        isLoadingPR = true
        let task = Task {
            defer {
                if accepts(context) { isLoadingPR = false }
            }
            do {
                let metadata = try await loadRevision(context)
                guard accepts(context), context.matches(metadata.context) else { return }
                guard case let .loaded(baseline) = metadata.state else {
                    setPRRevision(nil)
                    pullRequests = .noSupportedRemoteOrBranch("")
                    checkedAt = Date()
                    return
                }
                setPRRevision(baseline)
                let result = try await loadPullRequests(for: baseline)
                guard accepts(context), context.matches(result.context) else { return }
                let current = try await loadRevision(context)
                guard accepts(context), context.matches(current.context) else { return }
                guard case let .loaded(updated) = current.state else {
                    setPRRevision(nil)
                    return
                }
                setPRRevision(updated)
                guard Self.sameRevision(baseline, updated) else { return }
                pullRequests = result.state
                selectedPR = nil
                checkedAt = Date()
            } catch {
                if accepts(context) {
                    pullRequests = .offline("")
                    checkedAt = Date()
                }
            }
        }
        prTask = task
        return task
    }

    private func loadPullRequests(for snapshot: GitWorkspaceSnapshot) async throws -> PullRequestLookupResponse {
        if let loadPR { return try await loadPR(snapshot) }
        return try await pullRequestService.lookupPullRequests(
            context: snapshot.context, canonicalRepoPath: snapshot.repositoryRootPath,
            remoteURL: snapshot.remoteURL, branch: snapshot.branch, forceRefresh: true
        )
    }

    private func accepts(_ key: WorkspaceLookupContext) -> Bool {
        guard !Task.isCancelled, key == context else { return false }
        guard let currentContext else { return true }
        return currentContext() == key
    }

    private func updateRevision(_ new: GitWorkspaceSnapshot?) {
        if let snapshot {
            if new.map({ Self.sameRevision(snapshot, $0) }) != true {
                cancelPR()
                clearPR()
            }
        }
        snapshot = new
    }

    private func setPRRevision(_ new: GitWorkspaceSnapshot?) {
        if let snapshot, new.map({ Self.sameRevision(snapshot, $0) }) != true {
            clearPR()
            git = nil
            commits = []
            selectedCommit = nil
        }
        snapshot = new
    }

    private func clearPR() {
        pullRequests = .notChecked
        selectedPR = nil
        checkedAt = nil
    }

    private static func sameRevision(_ a: GitWorkspaceSnapshot, _ b: GitWorkspaceSnapshot) -> Bool {
        a.headSHA == b.headSHA && a.branch == b.branch && a.remoteURL == b.remoteURL &&
            a.repositoryRootPath == b.repositoryRootPath
    }
}

extension WindowState {
    var canInspectPi: Bool { session.controls.workerPhase == .ready }

    var canModifyBinding: Bool {
        canInspectPi && !session.hasActiveWork && !session.controls.isReconcilingHistory && session.controls.blockingDialogs.isEmpty &&
            session.controls.queue.steering.isEmpty && session.controls.queue.followUp.isEmpty
    }

    var inspectorContext: WorkspaceLookupContext? {
        guard canInspectPi || explicitlyOpenedWorkspace == activeDraftHandle,
              let directory = session.controls.workingDirectory else { return nil }
        return WorkspaceLookupContext(sessionHandle: activeDraftHandle, directoryPath: directory.path,
                                      sessionID: session.librarySummary.id)
    }

    var workspaceExists: Bool {
        guard let directory = session.controls.workingDirectory else { return false }
        return workspaceDirectoryExists(directory)
    }

    var canChooseWorkspace: Bool { session.controls.sessionFile == nil && !session.ownsWorker }

    var showsInspectorEmptyState: Bool {
        let usage = session.contextUsage
        return session.controls.workingDirectory == nil
            && !canInspectPi
            && session.controls.sessionFile == nil
            && usage.usedTokens == nil
            && usage.contextWindow == nil
            && usage.lifetimeUsage == nil
    }

    var showsAutoSummarizeToggle: Bool {
        canInspectPi
    }

    func revealInspector(_ section: InspectorSection) {
        showSessionInfo(atContext: section == .context)
        presentInspector().sections.insert(section)
        inspectorScrollTarget = section
        inspectorScrollRevision += 1
    }

    func refreshGitFromMenu(more: Bool = false) {
        revealInspector(.git)
        presentedInspector?.refreshGit(for: inspectorContext, more: more)
    }

    func lookupPullRequestsFromMenu() {
        revealInspector(.pullRequests)
        presentedInspector?.lookupPullRequests(for: inspectorContext)
    }

    func openRepository() {
        guard let url = presentedInspector?.repository?.repositoryURL else { return }
        openSafeHTTPS(url)
    }
}

func workspaceDirectoryExists(_ directory: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) && isDirectory.boolValue
}

@MainActor
func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

@MainActor
func openSafeHTTPS(_ url: URL) {
    guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil else { return }
    NSWorkspace.shared.open(url)
}
