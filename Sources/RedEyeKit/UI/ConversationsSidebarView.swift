import AppKit
import SwiftUI

public struct ConversationsSidebarView: View {
    @Bindable private var windowState: WindowState
    @FocusState private var isSearchFocused: Bool
    @State private var contentRequest: ContentRequest?
    @State private var contentResult: ContentSearchResult?
    @State private var currentDay = Date()
    @State private var dayObserver = DayChangeObserver()

    public init(windowState: WindowState) {
        self.windowState = windowState
    }

    public var body: some View {
        let presentation = currentSidebarPresentation
        let hasHistoryRows = !presentation.sections.isEmpty
        VStack(alignment: .leading, spacing: 8) {
            needsInputPill
            rowsList(presentation)
            if let status = discoveryStatusView {
                status
            }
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
        .onChange(of: hasHistoryRows, initial: true) { _, active in
            dayObserver.update(active: active) {
                currentDay = Date()
            }
        }
        .onDisappear {
            dayObserver.stop()
        }
        .task(id: contentRequest?.id) {
            guard let request = contentRequest else { return }
            let result = await SessionContentSearcher().search(rows: request.rows, query: request.query)
            guard !Task.isCancelled, contentRequest?.id == request.id else { return }
            contentResult = result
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
            NativePopupMenuButton {
                Self.makeFilterMenu(
                    windowState: windowState,
                    hasActiveContentSearch: contentRequest != nil,
                    hasContentResults: contentResult != nil,
                    startContentSearch: { startContentSearch() },
                    cancelContentSearch: { cancelContentSearch() }
                )
            } label: {
                Label("Filters and Library Actions", systemImage: "slider.horizontal.3")
                    .labelStyle(.iconOnly)
                    .frame(width: 20, height: RedEyeMetrics.controlHeight)
                    .contentShape(Rectangle())
                    .modifier(NeutralIconForeground(emphasis: hasActiveFilters ? RedEyeBrand.accent : nil))
            }
            .fixedSize()
            .help("Filters and Library Actions")
            .accessibilityLabel("Filters and Library Actions")
        }
        .font(.caption)
        .controlSize(.small)
        .frame(height: RedEyeMetrics.controlHeight)
        .padding(.horizontal, 6)
        .background(isSearchFocused ? RedEyeBrand.subtleSurface : .clear, in: RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius))
        .padding(.horizontal, 6)
        .padding(.bottom, 6)
    }

    @MainActor
    static func makeFilterMenu(
        windowState: WindowState,
        hasActiveContentSearch: Bool,
        hasContentResults: Bool,
        startContentSearch: @escaping () -> Void,
        cancelContentSearch: @escaping () -> Void
    ) -> NSMenu {
        let menu = NSMenu(title: "Filters and Library Actions")
        menu.autoenablesItems = false

        let groupMenu = NSMenu(title: "Group by")
        groupMenu.autoenablesItems = false
        for mode in ConversationGroupingMode.allCases {
            groupMenu.addItem(
                NativePopupMenu.makeItem(
                    mode.displayName,
                    isChecked: windowState.preferences.groupingMode == mode
                ) {
                    windowState.setGroupingMode(mode)
                }
            )
        }
        menu.addItem(NativePopupMenu.makeSubmenuItem("Group by", submenu: groupMenu))
        menu.addItem(.separator())

        menu.addItem(
            NativePopupMenu.makeItem("Named Only", isChecked: windowState.libraryNamedOnly) {
                windowState.libraryNamedOnly.toggle()
            }
        )
        menu.addItem(
            NativePopupMenu.makeItem("Current Directory", isChecked: windowState.libraryCurrentDirectoryOnly) {
                windowState.libraryCurrentDirectoryOnly.toggle()
            }
        )
        menu.addItem(
            NativePopupMenu.makeItem("Show Missing Workspaces", isChecked: windowState.libraryShowMissingWorkspaces) {
                windowState.libraryShowMissingWorkspaces.toggle()
            }
        )

        let sortMenu = NSMenu(title: "Sort Order")
        sortMenu.autoenablesItems = false
        for (title, order) in [
            ("Last Updated", LibrarySortOrder.recent),
            ("Thread", LibrarySortOrder.thread),
            ("Relevance", LibrarySortOrder.relevance)
        ] {
            sortMenu.addItem(
                NativePopupMenu.makeItem(title, isChecked: windowState.librarySortOrder == order) {
                    windowState.librarySortOrder = order
                }
            )
        }
        menu.addItem(NativePopupMenu.makeSubmenuItem("Sort Order", submenu: sortMenu))
        menu.addItem(.separator())

        if !hasActiveContentSearch {
            let canSearch = !windowState.conversationsSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            menu.addItem(
                NativePopupMenu.makeItem("Search File Contents", isEnabled: canSearch) {
                    startContentSearch()
                }
            )
        } else {
            let title = hasContentResults ? "Clear Content Search" : "Stop Content Search"
            menu.addItem(
                NativePopupMenu.makeItem(title) {
                    cancelContentSearch()
                }
            )
        }
        menu.addItem(.separator())

        menu.addItem(
            NativePopupMenu.makeItem("Open Pi Conversation…") {
                Task { await windowState.openConversation() }
            }
        )
        menu.addItem(
            NativePopupMenu.makeItem("Add History Folder…") {
                windowState.addHistoryFolder()
            }
        )
        menu.addItem(
            NativePopupMenu.makeItem("Refresh History") {
                windowState.refreshLibrary()
            }
        )
        return menu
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

    private var discoveryStatusView: AnyView? {
        guard !windowState.unavailableLibraryRoots.isEmpty
            || windowState.pendingOpen != nil
            || (windowState.activeLibraryScans > 0 && !windowState.libraryDiscoveryComplete)
            || windowState.libraryError != nil
            || contentRequest != nil else {
            return nil
        }
        return AnyView(discoveryStatus)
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

    private var currentSidebarPresentation: SidebarPresentation {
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
        return Self.sidebarPresentation(
            sections: rawSections,
            untouchedDraftIdentities: untouchedDrafts,
            isUnfiltered: isUnfiltered,
            discoveryComplete: windowState.libraryDiscoveryComplete,
            contentSearchPending: contentRequest != nil && contentResult == nil
        )
    }

    private func rowsList(_ presentation: SidebarPresentation) -> AnyView {
        if presentation.sections.isEmpty {
            return AnyView(
                VStack(alignment: .leading) {
                    if let emptyState = presentation.emptyState {
                        emptyLibraryView(emptyState)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            )
        }
        return AnyView(
            ConversationLibraryRows(
                windowState: windowState,
                sections: presentation.sections,
                requestRename: { presentRenameAlert(for: $0) },
                requestTrash: { presentTrashAlert(for: $0) }
            )
        )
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

    private func presentRenameAlert(for row: LibraryConversationRow) {
        let generation = windowState.libraryCoordinator(row)?.state.generation
        let field = NSTextField(string: row.hasExplicitName ? row.title : "")
        field.placeholderString = "Name"
        field.frame.size.width = 280
        let alert = NSAlert()
        alert.messageText = "Rename Conversation"
        alert.informativeText = "Enter a new name for \(row.title)."
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,
              windowState.libraryCoordinator(row)?.state.generation == generation else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Task { await rename(row, to: name) }
    }

    private func presentTrashAlert(for row: LibraryConversationRow) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move Conversation to Trash?"
        alert.informativeText = "Move \(row.title) (\(row.sessionFile?.lastPathComponent ?? row.title)) to Trash?"
        let moveButton = alert.addButton(withTitle: "Move to Trash")
        moveButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        windowState.trashLibraryFile(row)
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

@MainActor
final class DayChangeObserver {
    private var tokens: [NSObjectProtocol] = []
    private var needsRefreshOnActivate = false
    private let notificationCenter: NotificationCenter

    init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
    }

    func update(active: Bool, onChange: @escaping @MainActor () -> Void) {
        if active {
            guard tokens.isEmpty else { return }
            let shouldRefresh = needsRefreshOnActivate
            needsRefreshOnActivate = false
            for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
                tokens.append(
                    notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                        Task { @MainActor in onChange() }
                    }
                )
            }
            if shouldRefresh {
                onChange()
            }
        } else {
            needsRefreshOnActivate = true
            stop()
        }
    }

    func stop() {
        guard !tokens.isEmpty else { return }
        for token in tokens {
            notificationCenter.removeObserver(token)
        }
        tokens.removeAll()
        needsRefreshOnActivate = true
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
