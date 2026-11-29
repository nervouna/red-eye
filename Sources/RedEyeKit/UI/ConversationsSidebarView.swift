import SwiftUI

public struct ConversationsSidebarView: View {
    @Bindable private var windowState: WindowState
    @FocusState private var isSearchFocused: Bool
    @State private var contentRequest: ContentRequest?
    @State private var contentResult: ContentSearchResult?
    @State private var renameTarget: LibraryConversationRow?
    @State private var renameText = ""
    @State private var trashTarget: LibraryConversationRow?
    @State private var currentDay = Date()

    public init(windowState: WindowState) {
        self.windowState = windowState
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            needsInputPill
            rowsList
            discoveryStatus
            filterBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: windowState.focusRequestCounter, initial: true) {
            if windowState.focusTarget == .conversations { isSearchFocused = true }
        }
        .onChange(of: windowState.conversationsSearchQuery) { cancelContentSearch() }
        .onChange(of: windowState.contentSearchRequest, initial: true) {
            guard windowState.contentSearchRequest > 0 else { return }
            windowState.contentSearchRequest = 0
            startContentSearch()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in currentDay = Date() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in currentDay = Date() }
        .task(id: contentRequest?.id) {
            guard let request = contentRequest else { return }
            let result = await SessionContentSearcher().search(rows: request.rows, query: request.query)
            guard !Task.isCancelled, contentRequest?.id == request.id else { return }
            contentResult = result
        }
        .alert("Rename Conversation", isPresented: presenting($renameTarget), presenting: renameTarget) { row in
            TextField("Name", text: $renameText)
            Button("Rename") {
                let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                Task { await rename(row, to: name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("Enter a new name for \(row.title).")
        }
        .alert("Move Conversation to Trash?", isPresented: presenting($trashTarget), presenting: trashTarget) { row in
            Button("Move to Trash", role: .destructive) { windowState.trashLibraryFile(row) }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("Move \(row.title) (\(row.sessionFile?.lastPathComponent ?? row.title)) to Trash?")
        }
    }

    private var hasActiveFilters: Bool {
        windowState.libraryNamedOnly || windowState.libraryCurrentDirectoryOnly || windowState.libraryShowMissingWorkspaces
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Filter…", text: $windowState.conversationsSearchQuery)
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .accessibilityLabel("Search conversations")
            if windowState.conversationsSearchQuery.isEmpty {
                Text("⇧⌘F")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            } else {
                Button("Clear Filter", systemImage: "xmark.circle.fill") {
                    windowState.conversationsSearchQuery = ""
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Clear Filter")
            }
            Menu("Filters and Library Actions", systemImage: "slider.horizontal.3") {
                Picker("Group by", selection: Binding(
                    get: { windowState.preferences.groupingMode },
                    set: { windowState.setGroupingMode($0) }
                )) {
                    ForEach(ConversationGroupingMode.allCases) { mode in Text(mode.displayName).tag(mode) }
                }
                .accessibilityLabel("Group conversations by")
                Divider()
                Toggle("Named Only", isOn: $windowState.libraryNamedOnly)
                Toggle("Current Directory", isOn: $windowState.libraryCurrentDirectoryOnly)
                Toggle("Show Missing Workspaces", isOn: $windowState.libraryShowMissingWorkspaces)
                Picker("Sort Order", selection: $windowState.librarySortOrder) {
                    Text("Last Updated").tag(LibrarySortOrder.recent)
                    Text("Thread").tag(LibrarySortOrder.thread)
                    Text("Relevance").tag(LibrarySortOrder.relevance)
                }
                Divider()
                if contentRequest == nil {
                    Button("Search File Contents") { startContentSearch() }
                        .disabled(windowState.conversationsSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button(contentResult == nil ? "Stop Content Search" : "Clear Content Search") { cancelContentSearch() }
                }
                Divider()
                Button("Open Pi Conversation…") { Task { await windowState.openConversation() } }
                Button("Add History Folder…") { windowState.addHistoryFolder() }
                Button("Refresh History") { windowState.refreshLibrary() }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("Filters and Library Actions")
            .fixedSize()
            .labelStyle(.iconOnly)
            .modifier(NeutralIconForeground(emphasis: hasActiveFilters ? RedEyeBrand.accent : nil))
        }
        .font(.caption)
        .controlSize(.small)
        .frame(height: RedEyeMetrics.controlHeight)
        .padding(.horizontal, 6)
        .background(isSearchFocused ? RedEyeBrand.subtleSurface : .clear, in: RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius))
        .padding(.horizontal, 6)
        .padding(.bottom, 6)
    }

    @ViewBuilder private var needsInputPill: some View {
        let count = windowState.backgroundNeedsInput.count
        if count > 0 {
            Button {
                windowState.jumpToNeedsInput()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.bubble.fill")
                        .foregroundStyle(RedEyeBrand.needsInput)
                    Text("Needs Input (\(count))")
                        .fontWeight(.medium)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .accessibilityLabel("Jump to conversation needing input, \(count) waiting")
        }
    }

    @ViewBuilder private var discoveryStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !windowState.unavailableLibraryRoots.isEmpty {
                HStack {
                    Text("Some folders unavailable").help(windowState.unavailableLibraryRoots.map(\.path).joined(separator: "\n"))
                    Button("Retry") { windowState.refreshLibrary() }
                }
            }
            if windowState.pendingOpen != nil {
                ProgressView().controlSize(.mini).accessibilityLabel("Opening conversation…")
            } else if windowState.activeLibraryScans > 0 && !windowState.libraryDiscoveryComplete {
                ProgressView().controlSize(.mini).accessibilityLabel("Loading history…")
            }
            if let error = windowState.libraryError {
                VStack(alignment: .leading, spacing: 4) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(RedEyeBrand.needsInput)
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .help(error)
                    HStack(spacing: 6) {
                        if let file = windowState.missingWorkspaceFile {
                            Button("Locate…") { windowState.forkInAnotherDirectory(file: file, locating: true) }
                                .accessibilityLabel("Locate Missing Workspace…")
                        }
                        Button("Dismiss") {
                            windowState.libraryError = nil
                            windowState.missingWorkspaceFile = nil
                        }
                    }
                    .controlSize(.small)
                }
            }
            if let request = contentRequest {
                if let result = contentResult {
                    if !result.isComplete || result.truncatedFiles > 0 || !request.historyComplete {
                        Label("Partial content results", systemImage: "exclamationmark.magnifyingglass")
                            .foregroundStyle(RedEyeBrand.needsInput)
                    }
                } else {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel("Searching file contents…")
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
    }

    @ViewBuilder private var rowsList: some View {
        let rows = windowState.libraryRows
        let untouchedDrafts = Set(
            windowState.sessionRegistry.sessions.values
                .filter(\.isUntouchedEmptyDraft)
                .map { LibrarySessionIdentity.draft($0.librarySummary.handle) }
        )
        let rawSections: [LibrarySection] = if rows.allSatisfy({ untouchedDrafts.contains($0.id) }) {
            []
        } else {
            windowState.librarySections(for: rows, contentMatches: Set(contentResult?.matches.map(\.identity) ?? []), now: currentDay)
        }
        let isUnfiltered = windowState.conversationsSearchQuery.isEmpty
            && !windowState.libraryNamedOnly && !windowState.libraryCurrentDirectoryOnly
        let presentation = Self.sidebarPresentation(
            sections: rawSections,
            untouchedDraftIdentities: untouchedDrafts,
            isUnfiltered: isUnfiltered,
            discoveryComplete: windowState.libraryDiscoveryComplete,
            contentSearchPending: contentRequest != nil && contentResult == nil
        )
        if presentation.sections.isEmpty {
            VStack(alignment: .leading) {
                if let emptyState = presentation.emptyState {
                    emptyLibraryView(emptyState)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ConversationLibraryRows(windowState: windowState, sections: presentation.sections) { row in
                renameText = row.hasExplicitName ? row.title : ""
                renameTarget = row
            } requestTrash: { row in
                trashTarget = row
            }
        }
    }

    enum SidebarEmptyState: Equatable {
        case noConversationsYet
        case noMatches
    }

    struct SidebarPresentation: Equatable {
        let sections: [LibrarySection]
        let emptyState: SidebarEmptyState?
    }

    static func sidebarPresentation(
        sections: [LibrarySection],
        untouchedDraftIdentities: Set<LibrarySessionIdentity>,
        isUnfiltered: Bool,
        discoveryComplete: Bool,
        contentSearchPending: Bool
    ) -> SidebarPresentation {
        let allRows = sections.flatMap(\.rows)
        let hasOnlyUntouchedDrafts = !allRows.isEmpty && allRows.allSatisfy { untouchedDraftIdentities.contains($0.id) }
        let displayedSections = hasOnlyUntouchedDrafts ? [] : sections
        let emptyState: SidebarEmptyState?
        if displayedSections.isEmpty && discoveryComplete && !contentSearchPending {
            emptyState = isUnfiltered ? .noConversationsYet : .noMatches
        } else {
            emptyState = nil
        }
        return SidebarPresentation(sections: displayedSections, emptyState: emptyState)
    }

    @ViewBuilder
    private func emptyLibraryView(_ emptyState: SidebarEmptyState) -> some View {
        switch emptyState {
        case .noConversationsYet:
            VStack(alignment: .leading, spacing: 4) {
                Text("No conversations yet")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("Start typing to begin your first conversation.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 12)
        case .noMatches:
            Text("No matches")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 12)
        }
    }

    enum SidebarStatusBadge: Equatable {
        case working
        case needsInput
        case interrupted
        case missingFile
    }

    static func statusBadge(for row: LibraryConversationRow) -> SidebarStatusBadge? {
        if row.isMissingFile {
            return .missingFile
        }
        switch row.status {
        case .needsInput:
            return .needsInput
        case .interrupted:
            return .interrupted
        case .working:
            return .working
        case .draft, .ready, .saved:
            return nil
        }
    }

    private func rename(_ row: LibraryConversationRow, to name: String) async {
        if !row.hasActiveWorker {
            await windowState.activateLibraryRow(row)
            guard let file = row.sessionFile else { return }
            let directory = row.workingDirectory ?? windowState.libraryCoordinator(row)?.librarySummary.directory
            guard let directory, workspaceDirectoryExists(directory) else {
                windowState.libraryError = "Cannot rename \(row.title) because its recorded workspace folder is missing."
                return
            }
            let target = windowState.libraryCoordinator(row) ?? windowState.sessionRegistry.coordinator(
                for: SessionHandle(),
                workingDirectory: directory,
                executableURL: windowState.preferences.customPiExecutablePath.map { URL(fileURLWithPath: $0) }
            )
            await target.waitForParking()
            target.resumeSavedSession(sessionFile: file, workingDirectory: directory)
            await target.waitForLaunch()
        }
        guard let target = windowState.libraryCoordinator(row), target.controls.workerPhase == .ready else {
            if let error = windowState.libraryCoordinator(row)?.controls.lastError {
                windowState.libraryError = error
            }
            return
        }
        do { try await target.renameSession(name) }
        catch { windowState.libraryError = error.localizedDescription }
    }

    private func presenting<T>(_ target: Binding<T?>) -> Binding<Bool> {
        Binding(get: { target.wrappedValue != nil }, set: { if !$0 { target.wrappedValue = nil } })
    }

    private func startContentSearch() {
        let query = windowState.conversationsSearchQuery
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        contentResult = nil
        let complete = windowState.libraryDiscoveryComplete && windowState.unavailableLibraryRoots.isEmpty
        contentRequest = ContentRequest(query: query, rows: windowState.libraryRows, historyComplete: complete)
    }

    private func cancelContentSearch() {
        contentRequest = nil
        contentResult = nil
    }

    private struct ContentRequest {
        let id = UUID()
        let query: String
        let rows: [LibraryConversationRow]
        let historyComplete: Bool
    }
}

enum SidebarWorkspaceDisambiguation {
    static func subtitles(
        in sections: [LibrarySection],
        grouping: ConversationGroupingMode,
        collapsedSectionIDs: Set<String>
    ) -> [LibrarySessionIdentity: String] {
        let visibleSections = sections.filter { !collapsedSectionIDs.contains($0.id) }
        let pinnedIDs = Set(visibleSections.lazy.filter(\.isPinnedSection).flatMap(\.rows).map(\.id))
        if grouping == .workingDirectory && pinnedIDs.isEmpty { return [:] }

        let visibleRows = visibleSections.flatMap(\.rows)
        let labels = LibraryConversationRow.disambiguatedWorkspaceLabels(for: visibleRows.compactMap(\.workingDirectory))
        var subtitles: [LibrarySessionIdentity: String] = [:]
        for row in visibleRows {
            if grouping == .workingDirectory && !pinnedIDs.contains(row.id) { continue }
            guard !row.isMissingFile, let directory = row.workingDirectory else { continue }
            let path = LibrarySessionIdentity.canonicalPath(for: directory)
            if let label = labels[path] {
                subtitles[row.id] = label
            }
        }
        return subtitles
    }
}
