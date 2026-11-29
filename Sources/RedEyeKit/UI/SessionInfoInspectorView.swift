import AppKit
import SwiftUI

enum ContextMeterLevel: Equatable, Sendable {
    case unknown
    case normal
    case elevated
    case critical
}

struct ContextMeterMetrics: Equatable, Sendable {
    let level: ContextMeterLevel
    let clampedFraction: Double?

    init(percent: Double?) {
        guard let percent, percent.isFinite else {
            level = .unknown
            clampedFraction = nil
            return
        }
        let clampedPercent = min(max(percent, 0.0), 100.0)
        clampedFraction = clampedPercent / 100.0
        if clampedPercent > 85.0 {
            level = .critical
        } else if clampedPercent >= 70.0 {
            level = .elevated
        } else {
            level = .normal
        }
    }

    init(snapshot: ContextUsageSnapshot) {
        self.init(percent: snapshot.percent)
    }
}

enum PullRequestBadgeTone: Equatable, Sendable {
    case green
    case purple
    case gray
    case red
}

struct PullRequestBadgeAppearance: Equatable, Sendable {
    let label: String
    let tone: PullRequestBadgeTone

    init(state: PullRequestState, isDraft: Bool = false) {
        let effectiveState: PullRequestState = (isDraft && state == .open) ? .draft : state
        switch effectiveState {
        case .open:
            label = "Open"
            tone = .green
        case .merged:
            label = "Merged"
            tone = .purple
        case .draft:
            label = "Draft"
            tone = .gray
        case .closed:
            label = "Closed"
            tone = .red
        }
    }

    var color: Color {
        switch tone {
        case .green: .green
        case .purple: .purple
        case .gray: .secondary
        case .red: .red
        }
    }
}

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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copiedWorkspacePath = false
    @State private var copiedWorkspacePathToken = 0
    @State private var hoveredCommitID: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(InspectorSection.allCases) { section in
                        let isExpanded = inspector.sections.contains(section)
                        DisclosureGroup(isExpanded: Binding(
                            get: { inspector.sections.contains(section) },
                            set: { expanded in
                                let update = {
                                    if expanded { inspector.sections.insert(section) }
                                    else { inspector.sections.remove(section) }
                                }
                                if reduceMotion {
                                    update()
                                } else {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        update()
                                    }
                                }
                            }
                        )) {
                            if isExpanded {
                                content(section)
                                    .padding(.top, 6)
                                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                            }
                        } label: {
                            sectionHeader(section)
                        }
                        .id(section)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: windowState.inspectorScrollRevision, initial: true) {
                if let target = windowState.inspectorScrollTarget {
                    proxy.scrollTo(target, anchor: .top)
                }
            }
            .onChange(of: windowState.contextFocusRequest, initial: true) {
                guard windowState.contextFocusRequest > 0 else { return }
                inspector.sections.insert(.context)
                proxy.scrollTo(InspectorSection.context, anchor: .top)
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
        .task(id: copiedWorkspacePathToken) {
            guard copiedWorkspacePathToken > 0 else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            setCopiedPath(false)
        }
    }

    private func setCopiedPath(_ copied: Bool) {
        if reduceMotion {
            copiedWorkspacePath = copied
        } else {
            withAnimation(.easeInOut(duration: 0.15)) {
                copiedWorkspacePath = copied
            }
        }
    }

    private func loadExpandedGit() {
        guard inspector.sections.contains(.git), inspector.git == nil, !inspector.isLoadingGit else { return }
        inspector.refreshGit(for: windowState.inspectorContext)
    }

    @ViewBuilder
    private func sectionHeader(_ section: InspectorSection) -> some View {
        HStack(spacing: 6) {
            Text(section.rawValue)
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            switch section {
            case .workspace:
                EmptyView()
            case .git:
                headerRefreshButton(
                    help: "Refresh Git Commits",
                    disabled: windowState.inspectorContext == nil || inspector.isLoadingGit
                ) {
                    inspector.refreshGit(for: windowState.inspectorContext)
                }
            case .pullRequests:
                headerRefreshButton(
                    help: "Look Up Pull Requests",
                    disabled: windowState.inspectorContext == nil || inspector.isLoadingPR
                ) {
                    inspector.lookupPullRequests(for: windowState.inspectorContext)
                }
            case .context:
                headerRefreshButton(
                    help: "Refresh Context",
                    disabled: !windowState.session.canRefreshContext
                ) {
                    windowState.refreshContext()
                }
            case .usage:
                headerRefreshButton(
                    help: "Refresh Usage",
                    disabled: !windowState.session.canRefreshContext
                ) {
                    windowState.refreshContext()
                }
            }
        }
    }

    private func headerRefreshButton(help: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .font(.caption)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
    }

    @ViewBuilder
    private func content(_ section: InspectorSection) -> some View {
        switch section {
        case .workspace: workspace
        case .git: git
        case .pullRequests: pullRequests
        case .context: context
        case .usage: usage
        }
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let workspace = windowState.session.controls.workingDirectory {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.secondary)
                    Text(verbatim: workspace.lastPathComponent)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                HStack(alignment: .center, spacing: 6) {
                    Text(verbatim: workspace.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(workspace.path)
                    Spacer(minLength: 4)
                    Button {
                        copyToPasteboard(workspace.path)
                        setCopiedPath(true)
                        copiedWorkspacePathToken += 1
                    } label: {
                        Image(systemName: copiedWorkspacePath ? "checkmark" : "doc.on.doc")
                            .foregroundStyle(copiedWorkspacePath ? .green : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help(copiedWorkspacePath ? "Copied Path" : "Copy Path")
                    .accessibilityLabel(copiedWorkspacePath ? "Copied Path" : "Copy Path")

                    if windowState.workspaceExists {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([workspace])
                        } label: {
                            Image(systemName: "arrow.up.forward.square")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help("Reveal in Finder")
                        .accessibilityLabel("Reveal in Finder")
                    }
                }
                if !windowState.workspaceExists {
                    Text("The recorded workspace is missing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if hasWorkspaceSecondaryActions {
                    HStack(spacing: 6) {
                        if !windowState.workspaceExists, let file = windowState.session.controls.sessionFile {
                            Button("Locate…") { windowState.forkInAnotherDirectory(file: file, locating: true) }
                            Button("Fork…") { windowState.forkInAnotherDirectory(file: file) }
                        }
                        if inspector.repository != nil {
                            Button("Open Repository") { windowState.openRepository() }
                        }
                        if windowState.canChooseWorkspace {
                            Button("Choose Workspace…") { windowState.chooseWorkspace() }
                        }
                    }
                    .controlSize(.small)
                }
            } else {
                Text("No workspace selected")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if windowState.canChooseWorkspace {
                    Button("Choose Workspace…") { windowState.chooseWorkspace() }
                        .controlSize(.small)
                }
            }
        }
    }

    private var hasWorkspaceSecondaryActions: Bool {
        let missingWithFile = !windowState.workspaceExists && windowState.session.controls.sessionFile != nil
        return missingWithFile || inspector.repository != nil || windowState.canChooseWorkspace
    }

    private var git: some View {
        VStack(alignment: .leading, spacing: 8) {
            if inspector.isLoadingGit {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Reading Git commits")
            }
            switch inspector.git {
            case let .loaded(snapshot):
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.caption)
                    Text(verbatim: branchLabel(snapshot.branch))
                        .font(.caption.weight(.medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary, in: Capsule())

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(inspector.commits) { commit in
                        Button {
                            inspector.selectedCommit = commit
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(verbatim: commit.subject)
                                        .font(.callout)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 4)
                                    Text(verbatim: commit.shortSHA)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(commit.authorName), \(commit.authoredAt.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                commitRowBackground(for: commit),
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            hoveredCommitID = hovering ? commit.id : (hoveredCommitID == commit.id ? nil : hoveredCommitID)
                        }
                        .accessibilityAddTraits(inspector.selectedCommit == commit ? .isSelected : [])
                        .contextMenu {
                            Button("Copy SHA") { copyToPasteboard(commit.sha) }
                            if let url = commit.commitURL {
                                Button("Open Commit") { openSafeHTTPS(url) }
                            }
                        }
                    }
                }
                if let commit = inspector.selectedCommit {
                    HStack(spacing: 6) {
                        Button("Copy SHA") { copyToPasteboard(commit.sha) }
                        if let url = commit.commitURL {
                            Button("Open Commit") { openSafeHTTPS(url) }
                        }
                    }
                    .controlSize(.small)
                }
            case .notAGitRepository:
                Text("Not a Git repository")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .noCommitsYet:
                Text("No commits yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .gitUnavailable:
                Text("Git unavailable")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case nil:
                if !inspector.isLoadingGit {
                    Text("Open a workspace to see recent commits.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if inspector.commitLimitReached {
                Text("Showing up to 100 recent commits.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if inspector.canLoadMore {
                Button("Load More") { inspector.refreshGit(for: windowState.inspectorContext, more: true) }
                    .controlSize(.small)
            }
        }
    }

    private func commitRowBackground(for commit: GitCommitSummary) -> Color {
        if inspector.selectedCommit == commit {
            return Color.accentColor.opacity(0.14)
        }
        if hoveredCommitID == commit.id {
            return Color.primary.opacity(0.05)
        }
        return .clear
    }

    private func branchLabel(_ branch: GitBranchState) -> String {
        switch branch {
        case let .branch(name): name
        case let .detached(shortSHA): "Detached HEAD at \(shortSHA)"
        }
    }

    private var pullRequests: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch inspector.pullRequests {
            case .notChecked:
                HStack(spacing: 6) {
                    Text("Not checked")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let host = inspector.repository?.host {
                        Text(verbatim: host)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            case let .loaded(result):
                Text(verbatim: result.host)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(result.pullRequests) { pr in
                        let badge = PullRequestBadgeAppearance(state: pr.state, isDraft: pr.isDraft)
                        Button {
                            inspector.selectedPR = pr
                            if let url = pr.url { openSafeHTTPS(url) }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .center, spacing: 6) {
                                    Text(badge.label)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(badge.color)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(badge.color.opacity(0.14), in: Capsule())
                                    Text("#\(pr.number)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                    Text(verbatim: pr.title)
                                        .font(.callout)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                                Text("\(pr.baseRefName) ← \(pr.headRefName)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .disabled(pr.url?.scheme != "https")
                    }
                }
            case let .noMatch(host, _):
                Text("No matching pull requests on \(host)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .offline:
                Text("Pull request lookup unavailable or offline")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .signInRequired:
                Text("Sign in to gh to look up pull requests")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .missingClient:
                Text("GitHub CLI (gh) not found")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .noSupportedRemoteOrBranch:
                Text("No supported remote or branch")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let date = inspector.checkedAt {
                Text("Last check: \(date.formatted())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if inspector.isLoadingPR {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Looking up pull requests")
            }
            if case .notChecked = inspector.pullRequests {
                Button("Look Up Pull Requests") {
                    inspector.lookupPullRequests(for: windowState.inspectorContext)
                }
                .controlSize(.small)
                .disabled(windowState.inspectorContext == nil || inspector.isLoadingPR)
            }
        }
    }

    private var context: some View {
        let session = windowState.session
        let snapshot = session.contextUsage
        let metrics = ContextMeterMetrics(snapshot: snapshot)

        return VStack(alignment: .leading, spacing: 8) {
            ContextProgressBar(metrics: metrics, accessibleLabel: snapshot.accessibleLabel)

            VStack(alignment: .leading, spacing: 4) {
                if let used = snapshot.usedTokens, let window = snapshot.contextWindow {
                    InspectorKeyValueRow(
                        label: "Tokens",
                        value: "\(used.formatted()) / \(window.formatted())",
                        monospaced: true
                    )
                    InspectorKeyValueRow(
                        label: "Effective Window",
                        value: "\(window.formatted()) tokens",
                        monospaced: true
                    )
                } else {
                    InspectorKeyValueRow(label: "Tokens", value: "Unavailable")
                }

                InspectorKeyValueRow(
                    label: "Selected Model",
                    value: session.selectedModelLabel ?? "Pi default"
                )

                if let answering = session.answeringModel ?? snapshot.answeringModel {
                    InspectorKeyValueRow(label: "Answering Model", value: answering)
                }

                if let date = snapshot.lastUpdated {
                    InspectorKeyValueRow(label: "Last Updated", value: date.formatted())
                }

                if case .compacting = session.controls.runPhase {
                    InspectorKeyValueRow(label: "Status", value: "Compaction in progress")
                } else if snapshot.isStale {
                    InspectorKeyValueRow(label: "Status", value: "Estimate out of date")
                }

                HStack {
                    Text("Auto-Compaction")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle("Auto-Compaction", isOn: Binding(
                        get: { session.state.autoCompactionEnabled },
                        set: { windowState.setAutoCompaction($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                .disabled(!windowState.canInspectPi)
            }

            HStack(spacing: 6) {
                Button("Compact…") { windowState.presentation = .compact }
                    .disabled(!windowState.canModifyBinding)
                Button("Inspect Messages") { windowState.presentation = .messages }
                    .disabled(!windowState.canInspectPi)
            }
            .controlSize(.small)
        }
    }

    private var usage: some View {
        let session = windowState.session
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                InspectorKeyValueRow(label: "Session", value: windowState.selectedConversationTitle)
                if let id = session.librarySummary.id {
                    InspectorKeyValueRow(label: "Session ID", value: id, monospaced: true, selectable: true)
                }
                InspectorKeyValueRow(
                    label: "Storage",
                    value: session.controls.sessionFile == nil ? "Temporary or unsaved" : "Saved"
                )
                if let file = session.controls.sessionFile {
                    InspectorKeyValueRow(label: "File", value: file.lastPathComponent, selectable: true)
                }
                InspectorKeyValueRow(label: "Worker", value: session.librarySummary.status.displayName)
                InspectorKeyValueRow(label: "Run", value: session.controls.runPhase.displayName)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Lifetime Usage")
                    .font(.subheadline.weight(.semibold))
                Text("These totals are separate from current context usage.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let totals = session.contextUsage.lifetimeUsage {
                    LazyVGrid(columns: [
                        GridItem(.flexible(), spacing: 8, alignment: .leading),
                        GridItem(.flexible(), spacing: 8, alignment: .leading)
                    ], spacing: 8) {
                        InspectorMetricTile(
                            label: "Input / Output",
                            value: "\(totals.inputTokens.formatted()) / \(totals.outputTokens.formatted())"
                        )
                        InspectorMetricTile(
                            label: "Cache Read / Write",
                            value: "\(totals.cacheReadTokens.formatted()) / \(totals.cacheWriteTokens.formatted())"
                        )
                        InspectorMetricTile(
                            label: "Messages / Tools",
                            value: "\(totals.totalMessages) / \(totals.toolCalls)"
                        )
                        InspectorMetricTile(
                            label: "Estimated Cost",
                            value: totals.cost.formatted(.currency(code: "USD"))
                        )
                    }
                } else {
                    Text("Usage not available")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: windowState.bindingIdentity) {
            guard session.canRefreshContext, session.contextUsage.lifetimeUsage == nil else { return }
            try? await windowState.refreshContext(for: session)
        }
    }
}

private struct InspectorKeyValueRow: View {
    let label: String
    let value: String
    var monospaced: Bool = false
    var selectable: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            valueText
                .font(monospaced ? .callout.monospaced() : .callout)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private var valueText: some View {
        if selectable {
            Text(verbatim: value).textSelection(.enabled)
        } else {
            Text(verbatim: value)
        }
    }
}

private struct InspectorMetricTile: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.callout.monospacedDigit().weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct ContextProgressBar: View {
    let metrics: ContextMeterMetrics
    let accessibleLabel: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Context Usage")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(percentText)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(barColor)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.quaternary)
                    if let fraction = metrics.clampedFraction {
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(geometry.size.width * fraction, fraction > 0 ? 4 : 0))
                    }
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Context Usage")
        .accessibilityValue(accessibleLabel)
    }

    private var percentText: String {
        guard let fraction = metrics.clampedFraction else { return "Unknown" }
        return "\(Int((fraction * 100).rounded()))%"
    }

    private var barColor: Color {
        switch metrics.level {
        case .unknown: .secondary
        case .normal: .accentColor
        case .elevated: .orange
        case .critical: .red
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
