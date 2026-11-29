import SwiftUI

public struct ConversationsSidebarView: View {
    @Bindable private var windowState: WindowState
    @FocusState private var isSearchFocused: Bool
    @FocusState private var isListFocused: Bool
    @State private var focusedRow: LibrarySessionIdentity?
    @State private var contentRequest: ContentRequest?
    @State private var contentResult: ContentSearchResult?
    @State private var renameTarget: LibraryConversationRow?
    @State private var renameText = ""
    @State private var trashTarget: LibraryConversationRow?
    @State private var endTarget: LibraryConversationRow?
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
            Button(row.hasActiveWorker ? "Rename" : "Resume and Rename") {
                let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                Task { await rename(row, to: name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            if !row.hasActiveWorker { Text("Red Eye will resume \(row.title) in Pi to write the new name.") }
        }
        .alert("Move Conversation to Trash?", isPresented: presenting($trashTarget), presenting: trashTarget) { row in
            Button("Move to Trash", role: .destructive) { windowState.trashLibraryFile(row) }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("Move \(row.title) (\(row.sessionFile?.lastPathComponent ?? row.title)) to Trash?")
        }
        .alert("End Worker?", isPresented: presenting($endTarget), presenting: endTarget) { row in
            Button("End Worker", role: .destructive) {
                guard let target = windowState.libraryCoordinator(row) else { return }
                Task { await target.shutdown() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("Ending the worker for \(row.title) stops active work and discards its extension runtime state.")
        }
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
            Text("⇧⌘F")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Menu("Filters and Library Actions", systemImage: "slider.horizontal.3") {
                Picker("Group by", selection: Binding(
                    get: { windowState.preferences.groupingMode },
                    set: { windowState.setGroupingMode($0) }
                )) {
                    ForEach(ConversationGroupingMode.allCases) { mode in Text(mode.displayName).tag(mode) }
                }
                .accessibilityLabel("Group conversations by")
                Toggle("Named Only", isOn: $windowState.libraryNamedOnly)
                Toggle("Current Directory", isOn: $windowState.libraryCurrentDirectoryOnly)
                Toggle("Show Missing Workspaces", isOn: $windowState.libraryShowMissingWorkspaces)
                Picker("Sort Order", selection: $windowState.librarySortOrder) {
                    Text("Last Updated").tag(LibrarySortOrder.recent)
                    Text("Thread").tag(LibrarySortOrder.thread)
                    Text("Relevance").tag(LibrarySortOrder.relevance)
                }
                if contentRequest == nil {
                    Button("Search File Contents") { startContentSearch() }
                        .disabled(windowState.conversationsSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button(contentResult == nil ? "Stop Content Search" : "Clear Content Search") { cancelContentSearch() }
                }
                Button("Open Pi Conversation…") { Task { await windowState.openConversation() } }
                Button("Add History Folder…") { windowState.addHistoryFolder() }
                Button("Refresh History") { windowState.refreshLibrary() }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .help("Filters and Library Actions")
            .fixedSize()
            .labelStyle(.iconOnly)
            .modifier(NeutralIconForeground())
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
            } else if !windowState.libraryDiscoveryComplete {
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

    private var rowsList: some View {
        let matches = Set(contentResult?.matches.map(\.identity) ?? [])
        let rows = windowState.libraryRows
        let sections = windowState.librarySections(for: rows, contentMatches: matches, now: currentDay)
        let workspaceSubtitles = SidebarWorkspaceDisambiguation.subtitles(
            in: sections,
            grouping: windowState.preferences.groupingMode,
            collapsedSectionIDs: windowState.collapsedLibrarySections
        )
        let collapsedSections = windowState.collapsedLibrarySections
        let visibleRows = sections.filter { !collapsedSections.contains($0.id) }.flatMap(\.rows)
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(sections) { section in
                        Section {
                            if !collapsedSections.contains(section.id) {
                                ForEach(section.rows) { row in
                                    rowView(row, workspaceSubtitle: workspaceSubtitles[row.id])
                                        .id(row.id)
                                }
                            }
                        } header: {
                            sectionHeader(section, isExpanded: !collapsedSections.contains(section.id))
                        }
                    }
                    if windowState.libraryDiscoveryComplete && (contentRequest == nil || contentResult != nil) {
                        emptyLibraryMessage(rows: rows, sections: sections)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($isListFocused)
            .accessibilityLabel("Conversations")
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                guard let row = moveFocus(in: visibleRows, forward: press.key == .downArrow) else { return .ignored }
                scroll.scrollTo(row.id)
                return .handled
            }
            .onKeyPress(.return, phases: .down) { _ in
                guard let row = visibleRows.first(where: { $0.id == focusedRow }) else { return .ignored }
                activate(row)
                return .handled
            }
        }
        .onAppear { syncFocusedRow(in: rows) }
        .onChange(of: windowState.activeDraftHandle) { syncFocusedRow(in: windowState.libraryRows) }
        .onChange(of: windowState.bindingIdentity) { syncFocusedRow(in: windowState.libraryRows) }
        .onChange(of: isListFocused) {
            if isListFocused, !visibleRows.contains(where: { $0.id == focusedRow }) {
                focusedRow = visibleRows.first?.id
            }
            windowState.libraryTarget = isListFocused ? focusedRow : nil
        }
        .onChange(of: focusedRow) { if isListFocused { windowState.libraryTarget = focusedRow } }
        .onDisappear { windowState.libraryTarget = nil }
    }

    @ViewBuilder
    private func emptyLibraryMessage(rows: [LibraryConversationRow], sections: [LibrarySection]) -> some View {
        let isUnfiltered = windowState.conversationsSearchQuery.isEmpty
            && !windowState.libraryNamedOnly && !windowState.libraryCurrentDirectoryOnly
        let hasOnlyDrafts = rows.allSatisfy { $0.status == .draft }
        if sections.isEmpty {
            Text(isUnfiltered && hasOnlyDrafts ? "No conversations yet" : "No matches")
                .foregroundStyle(.secondary)
        } else if isUnfiltered && sections.lazy.flatMap(\.rows).allSatisfy({ $0.status == .draft }) {
            Text("No conversations yet").foregroundStyle(.secondary)
        }
    }

    private func moveFocus(in rows: [LibraryConversationRow], forward: Bool) -> LibraryConversationRow? {
        guard let first = rows.indices.first, let last = rows.indices.last else { return nil }
        let next: Int
        if let current = rows.firstIndex(where: { $0.id == focusedRow }) {
            next = forward ? min(current + 1, last) : max(current - 1, first)
        } else {
            next = forward ? first : last
        }
        let row = rows[next]
        focusedRow = row.id
        return row
    }

    private func syncFocusedRow(in rows: [LibraryConversationRow]) {
        focusedRow = windowState.displayedRowIdentity(in: rows)
    }

    private func activate(_ row: LibraryConversationRow) {
        isListFocused = true
        focusedRow = row.id
        Task {
            await windowState.activateLibraryRow(row)
            if !windowState.isSelected(row) {
                syncFocusedRow(in: windowState.libraryRows)
            }
        }
    }

    private func sectionHeader(_ section: LibrarySection, isExpanded: Bool) -> some View {
        let attentionCount = section.rows.count { $0.status == .needsInput }
        return Button {
            if isExpanded { windowState.collapsedLibrarySections.insert(section.id) }
            else { windowState.collapsedLibrarySections.remove(section.id) }
        } label: {
            HStack(spacing: 5) {
                Text(section.title)
                    .lineLimit(1)
                Text(section.rows.count.formatted())
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Spacer(minLength: 4)
                if attentionCount > 0 {
                    Text("\(attentionCount) needs you")
                        .foregroundStyle(RedEyeBrand.needsInput)
                }
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }

    private func rowView(_ row: LibraryConversationRow, workspaceSubtitle: String?) -> some View {
        let isSelected = windowState.isSelected(row)
        let hasKeyboardFocus = isListFocused && focusedRow == row.id
        let card = RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(row.title)
                    .font(.subheadline)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if row.lastUpdated != .distantPast {
                    TimelineView(.periodic(from: row.lastUpdated, by: 60)) { context in
                        Text(CompactRelativeTimeFormatter.format(row.lastUpdated, now: context.date))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .fixedSize()
                }
                statusIndicator(for: row)
            }
            if let workspaceSubtitle {
                Text(verbatim: workspaceSubtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, workspaceSubtitle == nil ? 0 : 3)
        .padding(.horizontal, 6)
        .frame(minHeight: RedEyeMetrics.controlHeight)
        .background {
            if isSelected {
                card.fill(RedEyeBrand.sidebarSelectedCard)
                    .shadow(color: .black.opacity(0.09), radius: 2, y: 1)
            }
        }
        .overlay {
            if hasKeyboardFocus {
                card.strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { activate(row) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction { activate(row) }
        .accessibilityHint(row.isEphemeral ? "Unsaved" : "")
        .help(row.workingDirectory?.path ?? row.title)
        .contextMenu { rowActions(row) }
    }

    @ViewBuilder
    private func statusIndicator(for row: LibraryConversationRow) -> some View {
        if row.isMissingFile {
            ConversationStatusSymbol(symbol: "exclamationmark.triangle.fill", color: RedEyeBrand.needsInput, label: "Missing File")
        } else {
            switch row.status {
            case .needsInput:
                ConversationStatusSymbol(symbol: "circle.circle", color: RedEyeBrand.needsInput, label: "Needs Input")
            case .interrupted:
                ConversationStatusSymbol(symbol: "exclamationmark.circle.fill", color: RedEyeBrand.accent, label: "Interrupted")
            case .working:
                ConversationStatusSymbol(symbol: "circle.dotted", color: RedEyeBrand.working, label: "Working")
            case .draft:
                ConversationStatusSymbol(symbol: "circle", color: .secondary.opacity(0.65), label: "Draft")
            case .ready:
                ConversationStatusSymbol(symbol: "checkmark.circle.fill", color: .primary, label: "Ready")
            case .saved:
                ConversationStatusSymbol(symbol: "checkmark", color: .secondary.opacity(0.65), label: "Saved")
            }
        }
    }

    @ViewBuilder private func rowActions(_ row: LibraryConversationRow) -> some View {
        Button(row.isPinned ? "Unpin" : "Pin") { windowState.togglePin(row) }
        if row.isMissingFile {
            Button("Locate…") { windowState.locateMissingPin(row) }
        } else {
            Button(row.hasActiveWorker ? "Rename…" : "Resume and Rename…") {
                renameText = row.hasExplicitName ? row.title : ""
                renameTarget = row
            }
            .disabled(!row.hasActiveWorker && row.sessionFile == nil)
            if let target = windowState.libraryCoordinator(row), row.hasActiveWorker {
                Button(target.keepLive ? "Allow Worker to Park" : "Keep Worker Live") { target.keepLive.toggle() }
                Button("End Worker…") { endTarget = row }
            }
            if row.sessionFile != nil {
                Button("Reveal in Finder") { windowState.revealLibraryFile(row) }
                Button("Move to Trash…", role: .destructive) { trashTarget = row }
                    .disabled(row.hasActiveWorker)
            }
        }
    }

    private func rename(_ row: LibraryConversationRow, to name: String) async {
        if !row.hasActiveWorker { await windowState.activateLibraryRow(row) }
        guard let target = windowState.libraryCoordinator(row), target.controls.workerPhase == .ready else { return }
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

        let rowsByTitle = Dictionary(grouping: visibleSections.flatMap(\.rows), by: \.title)
        var subtitles: [LibrarySessionIdentity: String] = [:]
        for rows in rowsByTitle.values where rows.count > 1 {
            let labels = LibraryConversationRow.disambiguatedWorkspaceLabels(for: rows.compactMap(\.workingDirectory))
            guard labels.count > 1 else { continue }
            for row in rows where grouping != .workingDirectory || pinnedIDs.contains(row.id) {
                guard let directory = row.workingDirectory else { continue }
                let path = LibrarySessionIdentity.canonicalPath(for: directory)
                subtitles[row.id] = labels[path]
            }
        }
        return subtitles
    }
}
