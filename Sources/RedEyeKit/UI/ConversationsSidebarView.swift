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
            searchBar
            needsInputPill
            discoveryStatus
            rowsList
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

    private var searchBar: some View {
        VStack(spacing: 4) {
            TextField("Search conversations…", text: $windowState.conversationsSearchQuery)
                .textFieldStyle(.roundedBorder)
                .focused($isSearchFocused)
                .accessibilityLabel("Search conversations")
            HStack(spacing: 6) {
                Picker("Group by", selection: Binding(
                    get: { windowState.preferences.groupingMode },
                    set: { windowState.setGroupingMode($0) }
                )) {
                    ForEach(ConversationGroupingMode.allCases) { mode in Text(mode.displayName).tag(mode) }
                }
                .labelsHidden()
                .accessibilityLabel("Group conversations by")
                Menu("Filters", systemImage: "line.3.horizontal.decrease.circle") {
                    Toggle("Named Only", isOn: $windowState.libraryNamedOnly)
                    Toggle("Current Directory", isOn: $windowState.libraryCurrentDirectoryOnly)
                    Picker("Sort Order", selection: $windowState.librarySortOrder) {
                        Text("Last Updated").tag(LibrarySortOrder.recent)
                        Text("Thread").tag(LibrarySortOrder.thread)
                        Text("Relevance").tag(LibrarySortOrder.relevance)
                    }
                    if contentRequest == nil {
                        Button("Search File Contents") { startContentSearch() }
                        .disabled(windowState.conversationsSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else {
                        Button("Stop Content Search") { cancelContentSearch() }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .labelStyle(.iconOnly)
                Menu("Library Actions", systemImage: "ellipsis.circle") {
                    Button("Open Pi Conversation…") { Task { await windowState.openConversation() } }
                    Button("Add History Folder…") { windowState.addHistoryFolder() }
                    Button("Refresh History") { windowState.refreshLibrary() }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .labelStyle(.iconOnly)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    @ViewBuilder private var needsInputPill: some View {
        let count = windowState.backgroundNeedsInput.count
        if count > 0 {
            Button {
                windowState.jumpToNeedsInput()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.bubble.fill")
                        .foregroundStyle(.orange)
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
                .background(Color.orange.opacity(0.14), in: Capsule())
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
            if !windowState.libraryDiscoveryComplete { Text("Loading history...") }
            if windowState.pendingOpen != nil { Text("Opening conversation…") }
            if let error = windowState.libraryError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                if let file = windowState.missingWorkspaceFile {
                    Button("Locate Missing Workspace…") { windowState.forkInAnotherDirectory(file: file, locating: true) }
                }
                Button("Dismiss") {
                    windowState.libraryError = nil
                    windowState.missingWorkspaceFile = nil
                }
            }
            if let request = contentRequest {
                HStack {
                    Text(contentSearchLabel(request))
                    Button(contentResult == nil ? "Cancel" : "Clear") { cancelContentSearch() }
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
        let directories = Set(rows.compactMap(\.workingDirectory))
        let labels = LibraryConversationRow.disambiguatedWorkspaceLabels(for: Array(directories))
        let labelsByDirectory = directories.reduce(into: [URL: String]()) { result, directory in
            result[directory] = labels[LibrarySessionIdentity.canonicalPath(for: directory)]
        }
        return List(selection: $focusedRow) {
            ForEach(sections) { section in
                let isGroupedByDay = windowState.preferences.groupingMode == .day && section.id != "pinned"
                Section(isExpanded: expansion(for: section)) {
                    ForEach(section.rows) { row in
                        rowView(
                            row,
                            workspaceLabel: row.workingDirectory.flatMap { labelsByDirectory[$0] },
                            isGroupedByDay: isGroupedByDay
                        )
                        .tag(row.identity)
                    }
                } header: {
                    Text(section.title)
                }
            }
            if sections.isEmpty && windowState.libraryDiscoveryComplete && (contentRequest == nil || contentResult != nil) {
                Text(rows.allSatisfy { $0.status == .draft } && windowState.conversationsSearchQuery.isEmpty
                     && !windowState.libraryNamedOnly && !windowState.libraryCurrentDirectoryOnly ? "No conversations yet" : "No matches")
                    .foregroundStyle(.secondary)
            } else if windowState.libraryDiscoveryComplete && sections.lazy.flatMap(\.rows).allSatisfy({ $0.status == .draft })
                        && windowState.conversationsSearchQuery.isEmpty && !windowState.libraryNamedOnly && !windowState.libraryCurrentDirectoryOnly {
                Text("No conversations yet").foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
        .focused($isListFocused)
        .onAppear { syncFocusedRow(in: rows) }
        .onChange(of: windowState.activeDraftHandle) { syncFocusedRow(in: windowState.libraryRows) }
        .onChange(of: windowState.bindingIdentity) { syncFocusedRow(in: windowState.libraryRows) }
        .onChange(of: isListFocused) { windowState.libraryTarget = isListFocused ? focusedRow : nil }
        .onChange(of: focusedRow) { if isListFocused { windowState.libraryTarget = focusedRow } }
        .onDisappear { windowState.libraryTarget = nil }
        .onKeyPress(.return) {
            let expanded = sections.lazy.filter { !windowState.collapsedLibrarySections.contains($0.id) }
            guard let focusedRow, let row = expanded.flatMap(\.rows).first(where: { $0.identity == focusedRow }) else { return .ignored }
            activate(row)
            return .handled
        }
    }

    private func syncFocusedRow(in rows: [LibraryConversationRow]) {
        focusedRow = windowState.displayedRowIdentity(in: rows)
    }

    private func activate(_ row: LibraryConversationRow) {
        focusedRow = row.id
        Task {
            await windowState.activateLibraryRow(row)
            if !windowState.isSelected(row) {
                syncFocusedRow(in: windowState.libraryRows)
            }
        }
    }

    private func rowView(_ row: LibraryConversationRow, workspaceLabel: String?, isGroupedByDay: Bool) -> some View {
        let isSelected = windowState.isSelected(row)
        let timestamp = SidebarTimestampFormatter.format(
            row.lastUpdated,
            now: currentDay,
            isGroupedByDay: isGroupedByDay
        )
        let secondaryCaption = secondaryLine(for: row, workspaceLabel: workspaceLabel)

        return VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    statusIndicator(for: row)
                    Text(row.title)
                        .font(.subheadline)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !timestamp.isEmpty {
                        Text(timestamp)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
                if let secondaryCaption {
                    Text(secondaryCaption)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                isSelected && focusedRow != row.id ? Color.accentColor.opacity(0.10) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture().onEnded {
                    activate(row)
                }
            )
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            if row.isMissingFile {
                HStack {
                    Button("Locate…") { windowState.locateMissingPin(row) }
                    Button("Unpin") { windowState.togglePin(row) }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
        .contextMenu { rowActions(row) }
    }

    @ViewBuilder
    private func statusIndicator(for row: LibraryConversationRow) -> some View {
        if row.isMissingFile {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityLabel("Missing File")
        } else {
            switch row.status {
            case .needsInput:
                Image(systemName: "circle.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Needs Input")
            case .interrupted:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityLabel("Interrupted")
            case .working:
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel("Working")
            case .draft:
                Image(systemName: "circle")
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Draft")
            case .ready, .saved:
                EmptyView()
            }
        }
    }

    private func secondaryLine(for row: LibraryConversationRow, workspaceLabel: String?) -> String? {
        var parts: [String] = []
        if row.isMissingFile {
            parts.append("Missing File")
        } else if row.isEphemeral {
            parts.append("Unsaved")
        }
        if let workspaceLabel, !workspaceLabel.isEmpty {
            parts.append(workspaceLabel)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder private func rowActions(_ row: LibraryConversationRow) -> some View {
        Button(row.isPinned ? "Unpin" : "Pin") { windowState.togglePin(row) }
        if !row.isMissingFile {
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

    private func expansion(for section: LibrarySection) -> Binding<Bool> {
        Binding {
            !windowState.collapsedLibrarySections.contains(section.id)
        } set: { expanded in
            if expanded { windowState.collapsedLibrarySections.remove(section.id) }
            else { windowState.collapsedLibrarySections.insert(section.id) }
        }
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

    private func contentSearchLabel(_ request: ContentRequest) -> String {
        guard let contentResult else { return "Searching file contents…" }
        if !contentResult.isComplete || contentResult.truncatedFiles > 0 || !request.historyComplete {
            return "Partial content results"
        }
        return "Content search complete"
    }

    private struct ContentRequest {
        let id = UUID()
        let query: String
        let rows: [LibraryConversationRow]
        let historyComplete: Bool
    }
}

enum SidebarTimestampFormatter {
    static func format(
        _ date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current,
        isGroupedByDay: Bool = false
    ) -> String {
        guard date != .distantPast else { return "" }

        if calendar.isDate(date, inSameDayAs: now) {
            return formatTime(date, calendar: calendar, locale: locale)
        }

        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            if isGroupedByDay {
                return formatTime(date, calendar: calendar, locale: locale)
            }
            return "Yesterday"
        }

        if let sevenDaysAgo = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)),
           date >= sevenDaysAgo && date <= now {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = locale
            formatter.setLocalizedDateFormatFromTemplate("EEEE")
            return formatter.string(from: date)
        }

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    private static func formatTime(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
