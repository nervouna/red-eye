import AppKit
import Foundation
import UniformTypeIdentifiers

extension WindowState {
    var canDiscoverLibrary: Bool {
        hasPresentedComposer && effectiveLayout.conversations != .collapsed
    }

    func composerDidPresent() {
        if !hasPresentedComposer { hasPresentedComposer = true }
    }

    func discoverLibrary() async {
        guard canDiscoverLibrary, !libraryDiscoveryComplete, !Task.isCancelled else { return }
        let revision = libraryScanRevision
        do {
            try await Task.sleep(for: .milliseconds(120))
        } catch {
            return
        }
        guard canPublishDiscovery(revision) else { return }
        let environment = libraryEnvironment
        let extraRoots = preferences.extraSessionRoots.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let pins = preferences.pinnedReferences
        let recents = preferences.recentReferences
        let setupTask = Task.detached(priority: .utility) {
            let roots = SessionDiscoveryScanner.defaultSessionRoots(environment: environment, extraRoots: extraRoots)
            return (roots, Self.canonicalReferences(pins), Self.canonicalReferences(recents))
        }
        let (roots, canonicalPins, canonicalRecents) = await withTaskCancellationHandler {
            await setupTask.value
        } onCancel: {
            setupTask.cancel()
        }
        guard canPublishDiscovery(revision) else { return }
        var changed = false
        if pins != canonicalPins, preferences.pinnedReferences == pins {
            preferences.pinnedReferences = canonicalPins
            changed = true
        }
        if recents != canonicalRecents, preferences.recentReferences == recents {
            preferences.recentReferences = canonicalRecents
            changed = true
        }
        if changed { persistPreferences() }
        let batches = await SessionDiscoveryScanner().discover(
            roots: roots, pinnedReferences: preferences.pinnedReferences, recentReferences: preferences.recentReferences,
            knownPaths: Set(discoveredRows.keys)
        )
        for await batch in batches {
            guard canPublishDiscovery(revision) else { return }
            for row in batch.rows {
                if let path = row.identity.canonicalFilePath { discoveredRows[path] = row }
            }
            unavailableLibraryRoots = batch.unreadableRoots
            libraryDiscoveryComplete = batch.isComplete
        }
    }

    nonisolated private static func canonicalReferences(_ references: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for reference in references where reference.hasPrefix("/") {
            if Task.isCancelled { break }
            let path = LibrarySessionIdentity.canonicalPath(for: URL(fileURLWithPath: reference))
            if seen.insert(path).inserted { result.append(path) }
        }
        return result
    }

    private func canPublishDiscovery(_ revision: Int) -> Bool {
        !Task.isCancelled && canDiscoverLibrary && revision == libraryScanRevision
    }

    func refreshLibrary() {
        discoveredRows.removeAll()
        removedLibraryPaths.removeAll()
        libraryDiscoveryComplete = false
        unavailableLibraryRoots = []
        libraryScanRevision += 1
    }

    var libraryRows: [LibraryConversationRow] {
        let pins = Set(preferences.pinnedReferences)
        var saved = discoveredRows.filter { path, row in
            !removedLibraryPaths.contains(path) && (!row.isMissingFile || pins.contains(path))
        }
        for (path, row) in saved where row.isPinned != pins.contains(path) {
            saved[path] = row.withPin(pins.contains(path))
        }
        for path in pins.union(preferences.recentReferences).subtracting(removedLibraryPaths) where saved[path] == nil {
            if libraryDiscoveryComplete && !pins.contains(path) { continue }
            let file = URL(fileURLWithPath: path)
            let identity = LibrarySessionIdentity.saved(profileRoot: file.deletingLastPathComponent().path, canonicalFilePath: path)
            saved[path] = LibraryConversationRow(identity: identity, sessionFile: file, title: file.lastPathComponent,
                                                 isPinned: pins.contains(path), status: .saved, lastUpdated: .distantPast,
                                                 hasUnreadableMetadata: true)
        }
        var local: [LibraryConversationRow] = []
        for coordinator in sessionRegistry.sessions.values {
            let summary = coordinator.librarySummary
            if let file = summary.file {
                let path = file.path
                guard !removedLibraryPaths.contains(path) else { continue }
                let diskRow = saved[path]
                let identity = diskRow?.identity ?? .saved(profileRoot: file.deletingLastPathComponent().path, canonicalFilePath: path)
                saved[path] = summary.row(identity: identity, diskRow: diskRow, pinned: pins.contains(path) || coordinator.draftPinned)
            } else {
                local.append(summary.row(identity: .draft(summary.handle), diskRow: nil, pinned: coordinator.draftPinned))
            }
        }
        return local + saved.values
    }

    var librarySearchOptions: LibrarySearchOptions {
        LibrarySearchOptions(query: conversationsSearchQuery, namedOnly: libraryNamedOnly,
                             currentDirectoryOnly: libraryCurrentDirectoryOnly ? session.librarySummary.directory : nil,
                             sortOrder: librarySortOrder,
                             includeMissingWorkspaces: libraryShowMissingWorkspaces)
    }

    var librarySections: [LibrarySection] { librarySections(contentMatches: []) }

    func librarySections(contentMatches: Set<LibrarySessionIdentity>, now: Date = Date()) -> [LibrarySection] {
        librarySections(for: libraryRows, contentMatches: contentMatches, now: now)
    }

    func librarySections(for rows: [LibraryConversationRow], contentMatches: Set<LibrarySessionIdentity>, now: Date) -> [LibrarySection] {
        let options = librarySearchOptions
        if libraryCurrentDirectoryOnly && options.currentDirectoryOnly == nil { return [] }
        return SessionLibraryOrganizer.organize(rows: rows, groupingMode: preferences.groupingMode,
                                                searchOptions: options, now: now, contentMatches: contentMatches)
    }

    func isSelected(_ row: LibraryConversationRow) -> Bool {
        if let file = row.sessionFile { return session.librarySummary.file == file }
        return row.identity.draftHandle == activeDraftHandle
    }

    func displayedRowIdentity(in rows: [LibraryConversationRow]) -> LibrarySessionIdentity? {
        rows.first(where: { isSelected($0) })?.identity
    }

    func libraryCoordinator(_ row: LibraryConversationRow) -> SessionCoordinator? {
        if let handle = row.identity.draftHandle { return sessionRegistry.sessions[handle] }
        return row.sessionFile.flatMap(sessionRegistry.coordinator(forSessionFile:))
    }

    func activateLibraryRow(_ row: LibraryConversationRow) async {
        guard !row.isMissingFile, pendingOpen == nil else { return }
        if let coordinator = libraryCoordinator(row), row.sessionFile == nil || coordinator.isOpenForSelection {
            selectDraft(coordinator.librarySummary.handle)
            return
        }
        guard let file = row.sessionFile else { return }
        pendingOpen = row.identity
        defer {
            pendingOpen = nil
            sessionRegistry.setDisplayedSession(activeDraftHandle, forWindow: windowID)
        }
        let selection = librarySelectionRevision
        let directory: URL?
        if let known = row.workingDirectory ?? libraryCoordinator(row)?.librarySummary.directory {
            directory = known
        } else {
            directory = await Task.detached(priority: .userInitiated) { Self.recordedWorkspace(for: file) }.value
        }
        guard !Task.isCancelled, selection == librarySelectionRevision else { return }
        let label = Self.compactErrorTitle(row.title)
        guard let directory else {
            libraryError = "The recorded workspace for \(label) could not be read."
            return
        }
        guard workspaceDirectoryExists(directory) else {
            missingWorkspaceFile = file
            libraryError = "The recorded workspace for \(label) is missing: \(directory.path)"
            return
        }
        missingWorkspaceFile = nil
        let coordinator = sessionRegistry.coordinator(forSessionFile: file) ?? sessionRegistry.coordinator(
            for: SessionHandle(), workingDirectory: directory,
            executableURL: preferences.customPiExecutablePath.map { URL(fileURLWithPath: $0) }
        )
        await coordinator.waitForParking()
        guard !Task.isCancelled, selection == librarySelectionRevision else { return }
        coordinator.resumeSavedSession(sessionFile: file, workingDirectory: directory)
        await coordinator.waitForLaunch()
        if coordinator.controls.workerPhase == .ready {
            rememberRecent(file.path)
            if selection == librarySelectionRevision { selectDraft(coordinator.librarySummary.handle) }
        } else {
            libraryError = coordinator.controls.lastError ?? "Pi did not open \(label)."
        }
    }

    private static func compactErrorTitle(_ title: String, limit: Int = 48) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit - 1)) + "…"
    }

    func togglePin(_ row: LibraryConversationRow) {
        if let path = row.identity.canonicalFilePath {
            libraryCoordinator(row)?.draftPinned = false
            if row.isPinned { preferences.pinnedReferences.removeAll { $0 == path } }
            else { preferences.pinnedReferences.append(path) }
            persistPreferences()
        } else {
            libraryCoordinator(row)?.draftPinned.toggle()
        }
    }

    var boundLibraryPaths: [String] {
        sessionRegistry.orderedHandles.compactMap { handle in
            guard let summary = sessionRegistry.sessions[handle]?.librarySummary, summary.id != nil else { return nil }
            return summary.file?.path
        }
    }

    func persistBoundLibraryReferences(_ newPaths: [String]) {
        let draftPins = sessionRegistry.sessions.values.filter { $0.draftPinned && $0.librarySummary.id != nil }
        for coordinator in draftPins {
            guard let path = coordinator.librarySummary.file?.path else { continue }
            if !preferences.pinnedReferences.contains(path) { preferences.pinnedReferences.append(path) }
            coordinator.draftPinned = false
        }
        for path in newPaths { rememberRecent(path, save: false) }
        persistPreferences()
    }

    private func rememberRecent(_ path: String, save: Bool = true) {
        preferences.recentReferences.removeAll { $0 == path }
        preferences.recentReferences.insert(path, at: 0)
        preferences.recentReferences = Array(preferences.recentReferences.prefix(32))
        if save { persistPreferences() }
    }

    func addHistoryFolder() {
        let panel = NSOpenPanel()
        panel.title = "Add History Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let path = LibrarySessionIdentity.canonicalPath(for: folder)
        guard !preferences.extraSessionRoots.contains(path) else { return }
        preferences.extraSessionRoots.append(path)
        application?.historyRoots = preferences.extraSessionRoots
        persistPreferences()
        refreshLibrary()
    }

    func locateMissingPin(_ row: LibraryConversationRow) {
        guard let oldPath = row.identity.canonicalFilePath else { return }
        let panel = NSOpenPanel()
        panel.title = "Locate \(row.title)"
        if let type = UTType(filenameExtension: "jsonl") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let file = panel.url else { return }
        preferences.pinnedReferences.removeAll { $0 == oldPath }
        let path = LibrarySessionIdentity.canonicalPath(for: file)
        if !preferences.pinnedReferences.contains(path) { preferences.pinnedReferences.append(path) }
        persistPreferences()
        refreshLibrary()
    }

    func revealLibraryFile(_ row: LibraryConversationRow) {
        if let file = row.sessionFile { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }

    func trashLibraryFile(_ row: LibraryConversationRow) {
        let activeFiles = Set(sessionRegistry.sessions.values.filter(\.ownsWorker).compactMap { $0.librarySummary.file?.path })
        do {
            try SessionFileOperations.trashClosedSession(row: row, activeWorkerFiles: activeFiles)
            guard let path = row.identity.canonicalFilePath else { return }
            libraryCoordinator(row)?.forgetTrashedFile()
            removedLibraryPaths.insert(path)
            discoveredRows[path] = nil
            preferences.pinnedReferences.removeAll { $0 == path }
            preferences.recentReferences.removeAll { $0 == path }
            persistPreferences()
        } catch {
            libraryError = error.localizedDescription
        }
    }

    var backgroundNeedsInput: SessionsNeedingInput {
        sessionRegistry.nextSessionNeedingInput(excluding: activeDraftHandle)
    }

    func jumpToNeedsInput() {
        if let handle = backgroundNeedsInput.next { selectDraft(handle) }
    }
}
