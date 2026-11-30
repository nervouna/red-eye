import SwiftUI

struct EmptyConversationView: View {
    let window: WindowState
    let directory: URL?
    let insertStarter: (ComposerStarter) -> Void

    static func hasRecentFolderCandidates(for window: WindowState) -> Bool {
        !window.discoveredRows.isEmpty
            || !window.preferences.recentReferences.isEmpty
            || window.sessionRegistry.sessions.values.contains { $0.librarySummary.directory != nil }
    }

    static let chromeAllowanceHeight: CGFloat = 160

    static func availableHeight(forWindowHeight windowHeight: Double) -> CGFloat {
        max(0, CGFloat(windowHeight) - chromeAllowanceHeight)
    }

    static func usesScrollView(directory: URL?, hasCandidates: Bool, availableHeight: CGFloat) -> Bool {
        directory != nil || hasCandidates || (availableHeight > 0 && availableHeight < 300)
    }

    @ViewBuilder
    var body: some View {
        let hasCandidates = Self.hasRecentFolderCandidates(for: window)
        let availableHeight = Self.availableHeight(forWindowHeight: window.windowHeight)
        if Self.usesScrollView(directory: directory, hasCandidates: hasCandidates, availableHeight: availableHeight) {
            AnyView(
                ScrollView {
                    stageContent(hasCandidates: hasCandidates)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.center, for: .alignment)
            )
        } else {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                bareWelcomeStage
                    .padding(.horizontal, 22)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var bareWelcomeStage: some View {
        if window.canChooseWorkspace {
            VStack(spacing: 18) {
                chooseWorkspacePrompt
            }
        }
    }

    private func stageContent(hasCandidates: Bool) -> some View {
        VStack(spacing: 18) {
            if let directory {
                selectedStage(directory)
            } else if window.canChooseWorkspace {
                chooseWorkspacePrompt
                if hasCandidates {
                    RecentFoldersView(window: window)
                }
            }
        }
    }

    @ViewBuilder
    private var chooseWorkspacePrompt: some View {
        Image(systemName: "folder.badge.plus")
            .modifier(WorkspaceStageBadge())
        Text("Choose a project folder to get started")
            .font(.title2.weight(.semibold))
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
        Button("Choose Project Folder…") { window.chooseWorkspace() }
            .buttonStyle(ProminentActionButtonStyle())
    }

    private func selectedStage(_ directory: URL) -> some View {
        VStack(spacing: 18) {
            if window.canChooseWorkspace {
                Button { window.chooseWorkspace() } label: {
                    folderHeading(directory, canChange: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Change project folder, \(directory.lastPathComponent)")
                .help("Choose a different project folder")
            } else {
                folderHeading(directory, canChange: false)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { starterButtons }
                VStack(spacing: 6) { starterButtons }
            }
        }
    }

    private func folderHeading(_ directory: URL, canChange: Bool) -> some View {
        VStack(spacing: 5) {
            Image(systemName: "folder")
                .modifier(WorkspaceStageBadge())
                .padding(.bottom, 5)
            HStack(spacing: 6) {
                Text(verbatim: directory.lastPathComponent)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                if canChange {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            Text(verbatim: (directory.path as NSString).abbreviatingWithTildeInPath)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .help(directory.path)
    }

    private var starterButtons: some View {
        ForEach(ComposerStarter.allCases, id: \.self) { starter in
            Button { insertStarter(starter) } label: {
                HStack(spacing: 6) {
                    Text(starter.title)
                    Text(starter.rawValue)
                        .font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(RedEyeBrand.subtleSurface, in: .rect(cornerRadius: 4))
                }
                .fixedSize()
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
            .buttonStyle(WorkspaceStageButtonStyle())
            .accessibilityLabel("\(starter.title) (\(starter.rawValue))")
        }
    }
}

private struct WorkspaceStageBadge: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.title2.weight(.medium))
            .foregroundStyle(RedEyeBrand.accent)
            .frame(width: 54, height: 54)
            .background(RedEyeBrand.accent.opacity(0.08), in: .rect(cornerRadius: 14))
            .accessibilityHidden(true)
    }
}

private struct RecentFoldersView: View {
    let window: WindowState
    @State private var folders: [URL] = []

    var body: some View {
        let registry = window.sessionRegistry
        let sources = Sources(
            rows: window.discoveredRows,
            sessions: registry.orderedHandles.compactMap { registry.sessions[$0]?.librarySummary },
            references: window.preferences.recentReferences
        )
        VStack(alignment: .leading, spacing: 8) {
            if !folders.isEmpty {
                Text("Recent Folders")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 8)], spacing: 8) {
                    ForEach(folders, id: \.path) { folder in
                        folderButton(folder)
                    }
                }
            }
        }
        .frame(maxWidth: 420)
        .task(id: sources) {
            let result = await Task.detached(priority: .utility) {
                WindowState.recentWorkspaceFolders(
                    discoveredRows: Array(sources.rows.values), sessions: sources.sessions, recentReferences: sources.references
                ) { WindowState.existingWorkspaceFolder($0) }
            }.value
            if !Task.isCancelled { folders = result }
        }
    }

    private func folderButton(_ folder: URL) -> some View {
        Button { window.selectProjectFolder(folder) } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .foregroundStyle(RedEyeBrand.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: folder.lastPathComponent)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(verbatim: (folder.path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
        }
        .buttonStyle(WorkspaceStageButtonStyle())
        .help(folder.path)
    }

    private struct Sources: Equatable, Sendable {
        let rows: [String: LibraryConversationRow]
        let sessions: [LibrarySessionSummary]
        let references: [String]
    }
}

private struct ProminentActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        let fillOpacity = configuration.isPressed ? 0.82 : (hovering ? 0.92 : 1.0)
        return configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(RedEyeBrand.accent.opacity(fillOpacity), in: shape)
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 }
    }
}

private struct WorkspaceStageButtonStyle: ButtonStyle {
    @Environment(\.displayScale) private var displayScale
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius)
        return configuration.label
            .font(.callout)
            .background(hovering || configuration.isPressed ? RedEyeBrand.cardSurface : RedEyeBrand.elevatedSurface, in: shape)
            .overlay {
                shape.strokeBorder(RedEyeBrand.hairline, lineWidth: 1 / displayScale)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}
