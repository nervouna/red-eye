import AppKit
import SwiftUI

public struct SessionInfoInspectorView: View {
    let windowState: WindowState

    public init(windowState: WindowState) { self.windowState = windowState }

    public var body: some View {
        Group {
            if let inspector = windowState.presentedInspector {
                InspectorContents(windowState: windowState, inspector: inspector)
            } else {
                Color.clear.onAppear { windowState.presentInspector() }
            }
        }
    }
}

private struct InspectorContents: View {
    let windowState: WindowState
    let inspector: WindowInspector

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Session Info")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(InspectorSection.allCases) { section in
                            let isExpanded = inspector.sections.contains(section)
                            DisclosureGroup(isExpanded: Binding(get: { inspector.sections.contains(section) }, set: {
                                if $0 { inspector.sections.insert(section) }
                                else { inspector.sections.remove(section) }
                            })) {
                                if isExpanded { content(section).padding(.top, 6) }
                            } label: {
                                Text(section.rawValue).font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                            }
                            .id(section)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: windowState.inspectorScrollRevision, initial: true) {
                    if let target = windowState.inspectorScrollTarget { proxy.scrollTo(target, anchor: .top) }
                }
                .onChange(of: windowState.contextFocusRequest, initial: true) {
                    guard windowState.contextFocusRequest > 0 else { return }
                    inspector.sections.insert(.context)
                    proxy.scrollTo(InspectorSection.context, anchor: .top)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: windowState.inspectorContext, initial: true) {
            inspector.select(windowState.inspectorContext)
            loadExpandedGit()
        }
        .onChange(of: inspector.sections.contains(.git)) {
            if inspector.sections.contains(.git) { loadExpandedGit() }
            else { inspector.cancelGit() }
        }
        .onChange(of: inspector.sections.contains(.pullRequests)) {
            if !inspector.sections.contains(.pullRequests) { inspector.cancelPR() }
        }
        .onDisappear {
            if windowState.effectiveLayout.sessionInfo == .collapsed { inspector.cancel() }
        }
    }

    private func loadExpandedGit() {
        guard inspector.sections.contains(.git), inspector.git == nil, !inspector.isLoadingGit else { return }
        inspector.refreshGit(for: windowState.inspectorContext)
    }

    @ViewBuilder private func content(_ section: InspectorSection) -> some View {
        switch section {
        case .workspace: workspace
        case .git: git
        case .pullRequests: pullRequests
        case .context: context
        case .usage: usage
        }
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let workspace = windowState.session.controls.workingDirectory {
                Text(verbatim: workspace.lastPathComponent).font(.headline)
                Text(verbatim: workspace.path).font(.callout).textSelection(.enabled)
                Button("Copy Path") { copyToPasteboard(workspace.path) }
                if windowState.workspaceExists {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([workspace]) }
                } else {
                    Text("The recorded workspace is missing.").foregroundStyle(.secondary)
                    if let file = windowState.session.controls.sessionFile {
                        Button("Locate Missing Workspace…") { windowState.forkInAnotherDirectory(file: file, locating: true) }
                        Button("Fork in Another Directory…") { windowState.forkInAnotherDirectory(file: file) }
                    }
                }
                if inspector.repository != nil {
                    Button("Open Repository in Browser") { windowState.openRepository() }
                }
            } else {
                Text("No workspace selected").foregroundStyle(.secondary)
            }
            if windowState.canChooseWorkspace {
                Button("Choose Workspace…") { windowState.chooseWorkspace() }
            }
        }
    }

    private var git: some View {
        VStack(alignment: .leading, spacing: 6) {
            if inspector.isLoadingGit { ProgressView().controlSize(.small).accessibilityLabel("Reading Git commits") }
            switch inspector.git {
            case let .loaded(snapshot):
                Text(branchLabel(snapshot.branch)).font(.headline)
                ForEach(inspector.commits) { commit in
                    Button {
                        inspector.selectedCommit = commit
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: commit.subject).lineLimit(2)
                            Text(verbatim: commit.shortSHA).font(.caption.monospaced())
                            Text("\(commit.authorName), \(commit.authoredAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(inspector.selectedCommit == commit ? Color.accentColor.opacity(0.14) : .clear)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(inspector.selectedCommit == commit ? .isSelected : [])
                    .contextMenu {
                        Button("Copy SHA") { copyToPasteboard(commit.sha) }
                        if let url = commit.commitURL {
                            Button("Open Commit") { openSafeHTTPS(url) }
                        }
                    }
                }
                if let commit = inspector.selectedCommit {
                    Button("Copy SHA") { copyToPasteboard(commit.sha) }
                    if let url = commit.commitURL { Button("Open Selected Commit") { openSafeHTTPS(url) } }
                }
            case .notAGitRepository: Text("Not a Git repository")
            case .noCommitsYet: Text("No commits yet")
            case .gitUnavailable: Text("Git unavailable")
            case nil:
                if !inspector.isLoadingGit { Text("Open a workspace to see recent commits.") }
            }
            if inspector.commitLimitReached { Text("Showing up to 100 recent commits.").font(.caption) }
            HStack {
                Button("Refresh") { inspector.refreshGit(for: windowState.inspectorContext) }
                    .disabled(windowState.inspectorContext == nil || inspector.isLoadingGit)
                Button("Load More") { inspector.refreshGit(for: windowState.inspectorContext, more: true) }
                    .disabled(!inspector.canLoadMore)
            }
        }
    }

    private func branchLabel(_ branch: GitBranchState) -> String {
        switch branch {
        case let .branch(name): name
        case let .detached(shortSHA): "Detached HEAD at \(shortSHA)"
        }
    }

    private var pullRequests: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch inspector.pullRequests {
            case .notChecked:
                Text("Not checked")
                if let host = inspector.repository?.host { Text(verbatim: host).font(.caption) }
            case let .loaded(result):
                Text(verbatim: result.host).font(.headline)
                ForEach(result.pullRequests) { pr in
                    Button {
                        inspector.selectedPR = pr
                        if let url = pr.url { openSafeHTTPS(url) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("#\(pr.number) \(pr.title)")
                            Text("\(pr.baseRefName) ← \(pr.headRefName), \(pr.state.rawValue.capitalized)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.link)
                    .disabled(pr.url?.scheme != "https")
                }
            case let .noMatch(host, _): Text("No matching pull requests on \(host)")
            case .offline: Text("Pull request lookup unavailable or offline")
            case .signInRequired: Text("Sign in to gh to look up pull requests")
            case .missingClient: Text("GitHub CLI (gh) not found")
            case .noSupportedRemoteOrBranch: Text("No supported remote or branch")
            }
            if let date = inspector.checkedAt { Text("Last check: \(date.formatted())").font(.caption) }
            if inspector.isLoadingPR { ProgressView().controlSize(.small).accessibilityLabel("Looking up pull requests") }
            Button("Look Up Pull Requests") { inspector.lookupPullRequests(for: windowState.inspectorContext) }
                .disabled(windowState.inspectorContext == nil || inspector.isLoadingPR)
        }
    }

    private var context: some View {
        let session = windowState.session
        let snapshot = session.contextUsage
        return VStack(alignment: .leading, spacing: 6) {
            Text(snapshot.accessibleLabel).font(.callout)
            if let window = snapshot.contextWindow { Text("Effective window: \(window.formatted()) tokens") }
            Text("Selected model: \(session.selectedModelLabel ?? "Pi default")")
            if let answering = session.answeringModel ?? snapshot.answeringModel { Text("Answering model: \(answering)") }
            if let date = snapshot.lastUpdated { Text("Last updated: \(date.formatted())") }
            if snapshot.isStale { Text("Previous estimate is out of date.") }
            if case .compacting = session.controls.runPhase { Text("Compaction in progress") }
            else { Text("No compaction in progress") }
            Button("Refresh Context") { windowState.refreshContext() }.disabled(!session.canRefreshContext)
            Button("Compact with Instructions…") { windowState.presentation = .compact }.disabled(!windowState.canModifyBinding)
            Toggle("Auto-Compaction", isOn: Binding(get: { session.state.autoCompactionEnabled }, set: {
                windowState.setAutoCompaction($0)
            }))
            .disabled(!windowState.canInspectPi)
            Button("Inspect Current Messages") { windowState.presentation = .messages }.disabled(!windowState.canInspectPi)
        }
        .font(.callout)
    }

    private var usage: some View {
        let session = windowState.session
        return VStack(alignment: .leading, spacing: 6) {
            Text(windowState.selectedConversationTitle).font(.headline)
            if let id = session.librarySummary.id { Text("Session ID: \(id)").textSelection(.enabled) }
            if let file = session.controls.sessionFile { Text(verbatim: file.path).textSelection(.enabled) }
            Text(session.controls.sessionFile == nil ? "Temporary or unsaved" : "Saved")
            Text("Worker: \(session.librarySummary.status.displayName)")
            Text("Run: \(session.controls.runPhase.displayName)")
            Divider()
            Text("Lifetime Usage").font(.headline)
            Text("These totals are separate from current context usage.").foregroundStyle(.secondary)
            if let totals = session.contextUsage.lifetimeUsage {
                Text("Messages: \(totals.totalMessages) (\(totals.userMessages) user, \(totals.assistantMessages) assistant)")
                Text("Tool calls: \(totals.toolCalls), results: \(totals.toolResults)")
                Text("Tokens: \(totals.inputTokens.formatted()) input, \(totals.outputTokens.formatted()) output")
                Text("Cache: \(totals.cacheReadTokens.formatted()) read, \(totals.cacheWriteTokens.formatted()) written")
                Text("Cost: \(totals.cost.formatted(.currency(code: "USD")))")
            } else {
                Text("Usage not available")
            }
            Button("Refresh Usage") { windowState.refreshContext() }.disabled(!session.canRefreshContext)
        }
        .font(.callout)
        .task(id: windowState.bindingIdentity) {
            guard session.canRefreshContext, session.contextUsage.lifetimeUsage == nil else { return }
            try? await windowState.refreshContext(for: session)
        }
    }
}

private extension RunPhase {
    var displayName: String {
        switch self {
        case .idle: "Idle"
        case .working: "Working"
        case .retrying: "Retrying"
        case .compacting: "Compacting"
        case .stopping: "Stopping"
        case .interrupted: "Interrupted"
        }
    }
}
