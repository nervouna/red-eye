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

    var percentLabel: String {
        guard let clampedFraction else { return "—" }
        return "\(Int((clampedFraction * 100).rounded()))%"
    }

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
        case .green: RedEyeBrand.working
        case .purple: .purple
        case .gray: .secondary
        case .red: RedEyeBrand.accent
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
    @State private var copiedSessionID = false
    @State private var copiedSessionIDToken = 0
    @State private var isWorkspaceHovered = false
    @State private var hoveredCommitID: String?
    @FocusState private var workspaceActionFocus: WorkspaceAction?
    @State private var showsSessionDetails = false

    private enum WorkspaceAction: Hashable {
        case copy
        case reveal
    }

    var body: some View {
        Group {
            if windowState.showsInspectorEmptyState {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: RedEyeMetrics.inspectorSectionSpacing) {
                            ForEach(InspectorSection.allCases) { section in
                                InspectorSectionBlock(title: section.rawValue, isExpanded: expansion(for: section)) {
                                    content(section)
                                } actions: {
                                    sectionActions(section)
                                }
                                .id(section)
                            }
                        }
                        .padding(14)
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
        .task(id: copiedSessionIDToken) {
            guard copiedSessionIDToken > 0 else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copiedSessionID = false
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "sidebar.right")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(spacing: 5) {
                Text("No Session Details Yet")
                    .font(.subheadline.weight(.semibold))
                Text("Open a folder or start a conversation to see workspace activity, Git commits, and context usage.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: windowState.session.presentedModelLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityLabel("Selected Model: \(windowState.session.presentedModelLabel)")
            }
            if windowState.canChooseWorkspace {
                Button("Choose Folder…") { windowState.chooseWorkspace() }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private func expansion(for section: InspectorSection) -> Binding<Bool> {
        Binding {
            inspector.sections.contains(section)
        } set: { expanded in
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                if expanded { inspector.sections.insert(section) }
                else { inspector.sections.remove(section) }
            }
        }
    }

    @ViewBuilder
    private func sectionActions(_ section: InspectorSection) -> some View {
        switch section {
        case .workspace:
            if hasWorkspaceSecondaryActions {
                Menu("Workspace Actions", systemImage: "ellipsis.circle") {
                    if !windowState.workspaceExists, let file = windowState.session.controls.sessionFile {
                        Button("Locate Folder…") { windowState.forkInAnotherDirectory(file: file, locating: true) }
                        Button("Fork in Another Folder…") { windowState.forkInAnotherDirectory(file: file) }
                    }
                    if inspector.repository != nil {
                        Button("Open Repository") { windowState.openRepository() }
                    }
                    if windowState.canChooseWorkspace {
                        Button("Choose Folder…") { windowState.chooseWorkspace() }
                    }
                }
                .modifier(InspectorIconMenu())
            }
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
            Menu("Context & Usage Actions", systemImage: "ellipsis.circle") {
                Button("Summarize Context…") { windowState.presentation = .compact }
                    .disabled(!windowState.canModifyBinding)
                Button("Inspect Context Messages") { windowState.presentation = .messages }
                    .disabled(!windowState.canInspectPi)
                Button("Refresh Context") { windowState.refreshContext() }
                    .disabled(!windowState.session.canRefreshContext)
                if windowState.showsAutoSummarizeToggle {
                    Toggle("Auto-Summarize Context", isOn: autoCompaction)
                }
            }
            .modifier(InspectorIconMenu())
        }
    }

    private func headerRefreshButton(help: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .font(.caption)
                .modifier(NeutralIconForeground())
        }
        .buttonStyle(.plain)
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
        }
    }

    @ViewBuilder private var workspace: some View {
        if let workspace = windowState.session.controls.workingDirectory {
            HStack(spacing: 6) {
                Image(systemName: windowState.workspaceExists ? "folder" : "exclamationmark.triangle")
                    .foregroundStyle(windowState.workspaceExists ? Color.secondary : RedEyeBrand.needsInput)
                    .accessibilityLabel(windowState.workspaceExists ? "Folder" : "Recorded folder missing")
                Text(verbatim: NSString(string: workspace.path).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(workspace.path)
                Spacer(minLength: 0)
                workspaceButtons(workspace)
                    .opacity(isWorkspaceHovered || workspaceActionFocus != nil || copiedWorkspacePath ? 1 : 0.01)
            }
            .onHover { isWorkspaceHovered = $0 }
            .contextMenu {
                Button("Copy Path") { copyWorkspacePath(workspace) }
                if windowState.workspaceExists {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([workspace]) }
                }
            }
        } else if windowState.canChooseWorkspace {
            Button("Choose Folder…", systemImage: "folder") { windowState.chooseWorkspace() }
                .buttonStyle(.plain)
                .font(.caption)
        } else {
            Text("No folder selected")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func workspaceButtons(_ workspace: URL) -> some View {
        HStack(spacing: 6) {
            Button {
                copyWorkspacePath(workspace)
            } label: {
                Image(systemName: copiedWorkspacePath ? "checkmark" : "doc.on.doc")
                    .modifier(NeutralIconForeground(emphasis: copiedWorkspacePath ? RedEyeBrand.working : nil))
            }
            .focused($workspaceActionFocus, equals: .copy)
            .help(copiedWorkspacePath ? "Copied Path" : "Copy Path")
            .accessibilityLabel(copiedWorkspacePath ? "Copied Path" : "Copy Path")

            if windowState.workspaceExists {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([workspace])
                } label: {
                    Image(systemName: "arrow.up.forward.square")
                        .modifier(NeutralIconForeground())
                }
                .focused($workspaceActionFocus, equals: .reveal)
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal in Finder")
            }
        }
        .font(.caption)
        .buttonStyle(.plain)
        .controlSize(.small)
    }

    private func copyWorkspacePath(_ workspace: URL) {
        copyToPasteboard(workspace.path)
        setCopiedPath(true)
        copiedWorkspacePathToken += 1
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
                .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(inspector.commits) { commit in
                        commitRow(commit)
                    }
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
                    Text("No workspace selected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if inspector.commitLimitReached {
                Text("100 recent commits")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if inspector.canLoadMore {
                Button("Load More") { inspector.refreshGit(for: windowState.inspectorContext, more: true) }
                    .controlSize(.small)
            }
        }
    }

    private func commitRow(_ commit: GitCommitSummary) -> some View {
        let isSelected = inspector.selectedCommit == commit
        return HStack(spacing: 4) {
            Button {
                inspector.selectedCommit = commit
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: commit.subject)
                        .font(.callout)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(verbatim: commit.shortSHA).font(.caption2.monospaced())
                        Text(CompactRelativeTimeFormatter.format(commit.authoredAt))
                            .font(.caption2.monospacedDigit())
                    }
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .help("\(commit.authorName), \(commit.authoredAt.formatted())")

            if isSelected || hoveredCommitID == commit.id {
                Menu("Commit Actions", systemImage: "ellipsis") {
                    commitActions(commit)
                }
                .modifier(InspectorIconMenu())
            }
        }
        .padding(.vertical, 3)
        .onHover { hovering in
            if hovering { hoveredCommitID = commit.id }
            else if hoveredCommitID == commit.id { hoveredCommitID = nil }
        }
        .contextMenu { commitActions(commit) }
    }

    @ViewBuilder private func commitActions(_ commit: GitCommitSummary) -> some View {
        Button("Copy SHA") { copyToPasteboard(commit.sha) }
        if let url = commit.commitURL {
            Button("Open Commit") { openSafeHTTPS(url) }
        }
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
                                        .font(.system(size: 9, weight: .medium))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(badge.color.opacity(0.15), in: Capsule())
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
        }
    }

    private var autoCompaction: Binding<Bool> {
        Binding(
            get: { windowState.session.state.autoCompactionEnabled },
            set: { windowState.setAutoCompaction($0) }
        )
    }

    private var context: some View {
        let session = windowState.session
        let snapshot = session.contextUsage
        let isCompacting = switch session.controls.runPhase {
        case .compacting: true
        default: false
        }

        return VStack(alignment: .leading, spacing: 10) {
            if snapshot.hasUsageMetrics || isCompacting {
                HStack(spacing: 6) {
                    if snapshot.hasUsageMetrics {
                        ContextGauge(snapshot: snapshot)
                    }
                    if isCompacting {
                        ProgressView()
                            .controlSize(.mini)
                            .accessibilityLabel("Summarizing context")
                            .help("Summarizing context")
                    }
                }
            }
            HStack(spacing: 5) {
                Text(verbatim: session.presentedModelLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityLabel("Selected Model: \(session.presentedModelLabel)")
                if let answering = session.answeringModel ?? snapshot.answeringModel,
                   answering != session.selectedModelLabel {
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                    Text(verbatim: answering)
                        .lineLimit(1)
                        .accessibilityLabel("Answering Model: \(answering)")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if !snapshot.hasUsageMetrics {
                Text("Context usage appears once this conversation is active.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if windowState.showsAutoSummarizeToggle {
                Toggle("Auto-Summarize Context", isOn: autoCompaction)
                    .toggleStyle(.switch)
                    .tint(RedEyeBrand.accent)
                    .controlSize(.mini)
                    .font(.caption)
            }

            if let totals = snapshot.lifetimeUsage {
                let proportions = TokenProportions(
                    input: totals.inputTokens,
                    output: totals.outputTokens,
                    cacheRead: totals.cacheReadTokens,
                    cacheWrite: totals.cacheWriteTokens
                )
                VStack(alignment: .leading, spacing: 8) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            InspectorMetric(label: "Tokens", value: compactTokenCount(totals.totalTokens))
                            InspectorMetric(label: "Cost", value: totals.cost.formatted(.currency(code: "USD")))
                        }
                        GridRow {
                            InspectorMetric(label: "Messages", value: totals.totalMessages.formatted())
                            InspectorMetric(label: "Cache", value: proportions?.cache.formatted(.percent.precision(.fractionLength(0))) ?? "—")
                        }
                    }
                    if let proportions {
                        UsageProportionBar(proportions: proportions)
                    }
                }
            }

            if hasSessionDetails {
                DisclosureGroup("Session Details", isExpanded: $showsSessionDetails) {
                    sessionDetailsContent
                        .padding(.top, 6)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
        .task(id: windowState.bindingIdentity) {
            guard session.canRefreshContext, session.contextUsage.lifetimeUsage == nil else { return }
            try? await windowState.refreshContext(for: session)
        }
    }

    private var hasSessionDetails: Bool {
        let session = windowState.session
        return session.librarySummary.id != nil
            || session.controls.sessionFile != nil
            || session.contextUsage.lifetimeUsage != nil
            || windowState.canInspectPi
    }

    private var sessionDetailsContent: some View {
        let session = windowState.session
        return VStack(alignment: .leading, spacing: 6) {
            InspectorKeyValueRow(
                label: "Storage",
                value: session.controls.sessionFile == nil ? "Temporary" : "Saved"
            )
            InspectorKeyValueRow(
                label: "Status",
                value: session.librarySummary.status.displayName
            )
            if session.controls.runPhase != .idle {
                InspectorKeyValueRow(
                    label: "Activity",
                    value: session.controls.runPhase.displayName
                )
            }
            if let id = session.librarySummary.id {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Session ID")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text(verbatim: id)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button {
                        copyToPasteboard(id)
                        copiedSessionID = true
                        copiedSessionIDToken += 1
                    } label: {
                        Image(systemName: copiedSessionID ? "checkmark" : "doc.on.doc")
                            .font(.caption2)
                            .modifier(NeutralIconForeground(emphasis: copiedSessionID ? RedEyeBrand.working : nil))
                    }
                    .buttonStyle(.plain)
                    .help(copiedSessionID ? "Copied Session ID" : "Copy Session ID")
                    .accessibilityLabel(copiedSessionID ? "Copied Session ID" : "Copy Session ID")
                }
            }
            if let file = session.controls.sessionFile {
                InspectorKeyValueRow(label: "File", value: file.lastPathComponent, selectable: true)
            }
            if let totals = session.contextUsage.lifetimeUsage {
                InspectorKeyValueRow(label: "Input", value: totals.inputTokens.formatted(), monospaced: true)
                InspectorKeyValueRow(label: "Output", value: totals.outputTokens.formatted(), monospaced: true)
                InspectorKeyValueRow(label: "Cache Read", value: totals.cacheReadTokens.formatted(), monospaced: true)
                InspectorKeyValueRow(label: "Cache Write", value: totals.cacheWriteTokens.formatted(), monospaced: true)
                InspectorKeyValueRow(label: "Tools", value: totals.toolCalls.formatted(), monospaced: true)
            }
        }
        .foregroundStyle(.primary)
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
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            valueText
                .font(monospaced ? .caption.monospaced() : .caption)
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

private struct InspectorIconMenu: ViewModifier {
    func body(content: Content) -> some View {
        content
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .labelStyle(.iconOnly)
            .fixedSize()
            .modifier(NeutralIconForeground())
    }
}

private struct InspectorMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: value)
                .font(.system(size: 16, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

private struct ContextGauge: View {
    let snapshot: ContextUsageSnapshot

    var body: some View {
        let metrics = ContextMeterMetrics(snapshot: snapshot)
        HStack(spacing: 10) {
            ZStack {
                Circle().strokeBorder(.quaternary, lineWidth: 3)
                if let fraction = metrics.clampedFraction, fraction > 0 {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(gaugeColor(metrics.level), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            .padding(1.5)
            .frame(width: 38, height: 38)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(metrics.percentLabel)
                    .font(.system(size: 18, weight: .semibold).monospacedDigit())
                if let used = snapshot.usedTokens, let window = snapshot.contextWindow {
                    Text("\(compactTokenCount(used)) / \(compactTokenCount(window))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if snapshot.isStale {
                Image(systemName: "clock.badge.exclamationmark")
                    .foregroundStyle(RedEyeBrand.needsInput)
                    .help("Estimate out of date")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Context Usage")
        .accessibilityValue(snapshot.isStale ? "\(snapshot.accessibleLabel), Estimate out of date" : snapshot.accessibleLabel)
        .help(snapshot.lastUpdated.map { "Last Updated: \($0.formatted())" } ?? snapshot.accessibleLabel)
    }

    private func gaugeColor(_ level: ContextMeterLevel) -> Color {
        switch level {
        case .unknown: .secondary
        case .normal: RedEyeBrand.working
        case .elevated: RedEyeBrand.needsInput
        case .critical: RedEyeBrand.accent
        }
    }
}

private struct UsageProportionBar: View {
    let proportions: TokenProportions

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                Rectangle().fill(Color.secondary).frame(width: geometry.size.width * proportions.input)
                Rectangle().fill(RedEyeBrand.working).frame(width: geometry.size.width * proportions.output)
                Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: geometry.size.width * proportions.cache)
            }
        }
        .frame(height: 4)
        .clipShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Token Breakdown")
        .accessibilityValue(breakdown)
        .help(breakdown)
    }

    private var breakdown: String {
        let format = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0))
        return "Input \(proportions.input.formatted(format)), Output \(proportions.output.formatted(format)), Cache \(proportions.cache.formatted(format))"
    }
}

private func compactTokenCount(_ count: Int) -> String {
    let format = FloatingPointFormatStyle<Double>().precision(.fractionLength(0...1))
    if count >= 1_000_000 {
        return "\((Double(count) / 1_000_000).formatted(format))m"
    }
    if count >= 1_000 {
        return "\((Double(count) / 1_000).formatted(format))k"
    }
    return count.formatted()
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
