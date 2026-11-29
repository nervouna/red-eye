import AppKit
import Foundation
import UniformTypeIdentifiers
import Observation
import SwiftUI

public enum WindowFocusTarget: String, Sendable, Equatable, Hashable {
    case composer
    case conversations
    case sessionInfo
}

public struct DraftConversation: Sendable, Equatable, Identifiable {
    public let handle: SessionHandle
    public var text: String
    public let createdAt: Date
    public var updatedAt: Date
    public var title: String
    public var workspacePath: String?

    public var id: SessionHandle { handle }

    public init(
        handle: SessionHandle = SessionHandle(),
        text: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        title: String? = nil,
        workspacePath: String? = nil
    ) {
        self.handle = handle
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.title = title ?? Self.defaultTitle(for: text)
        self.workspacePath = workspacePath
    }

    public static func defaultTitle(for text: String) -> String {
        let firstLine = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let firstLine, !firstLine.isEmpty else {
            return "New Conversation"
        }
        if firstLine.count <= 60 {
            return firstLine
        }
        return String(firstLine.prefix(60))
    }

    public var isEmptyAndUnused: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && workspacePath == nil
    }
}

@Observable
@MainActor
public final class WindowState {
    public var preferences: AppPreferences
    public var windowWidth: Double {
        didSet {
            reconcileFocusAfterLayoutChange()
        }
    }
    public var lastExplicitlyShownPanel: PanelKind?
    public var isTranscriptSearchPresented: Bool
    public var transcriptSearchQuery: String
    public var conversationsSearchQuery: String
    public var focusTarget: WindowFocusTarget
    public var focusRequestCounter: Int
    public let windowID = UUID()
    public private(set) var drafts: [DraftConversation]
    public var activeDraftHandle: SessionHandle {
        didSet {
            sessionRegistry.setDisplayedSession(activeDraftHandle, forWindow: windowID)
            if oldValue != activeDraftHandle {
                if !sessionRegistry.displayedHandles.contains(oldValue) {
                    sessionRegistry.sessions[oldValue]?.cancelPreviewLoad()
                }
                librarySelectionRevision += 1
                composerPicker = nil
                composerError = nil
                presentedInspector?.select(inspectorContext)
                presentation = nil
                handoff = nil
                terminalHandoff = nil
                transcriptNavigation = nil
                transcriptSelection = nil
                concurrentSubmission = nil
                composerRenamePresented = false
                explicitPiSlash = nil
            }
        }
    }

    private let preferencesStore: PreferencesStore?
    let sessionRegistry: SessionRegistry
    let libraryEnvironment: [String: String]
    var hasPresentedComposer = false
    var libraryDiscoveryComplete = false
    var activeLibraryScans = 0
    var unavailableLibraryRoots: [URL] = []
    var libraryScanRevision = 0
    var discoveredRows: [String: LibraryConversationRow] = [:]
    var removedLibraryPaths: Set<String> = []
    var libraryNamedOnly = false
    var libraryCurrentDirectoryOnly = false
    var libraryShowMissingWorkspaces = false
    var librarySortOrder: LibrarySortOrder = .recent
    var collapsedLibrarySections: Set<String> = []
    var pendingOpen: LibrarySessionIdentity?
    var librarySelectionRevision = 0
    var libraryError: String?
    var missingWorkspaceFile: URL?
    var contextFocusRequest = 0
    let application: RedEyeApplicationState?
    private(set) var presentedInspector: WindowInspector?
    var explicitlyOpenedWorkspace: SessionHandle?
    var inspectorScrollTarget: InspectorSection?
    var inspectorScrollRevision = 0
    var presentation: WindowPresentation?
    var handoff: TerminalHandoff?
    var terminalHandoff: String?
    var settingsRequest = 0
    var shortcutsRequest = 0
    var temporaryDrafts: Set<SessionHandle> = []
    var showThinking = true
    var transcriptNavigation: TranscriptNavigation?
    var transcriptSelection: TimelineRowIdentity?
    var contentSearchRequest = 0
    var findRequest = 0
    var insertPathRequest = 0
    var requestFocusRevision = 0
    var libraryTarget: LibrarySessionIdentity?
    var composerPicker: ComposerPicker?
    var composerError: String?
    var concurrentSubmission: ConcurrentSubmission?
    var composerRenamePresented = false
    var explicitPiSlash: String?
    @ObservationIgnored private var transcriptReadingStates: [SessionHandle: TranscriptReadingState] = [:]
    @ObservationIgnored var contextRefreshTask: (key: ContextRefreshKey, task: Task<Void, Error>)?

    public init(
        draftText: String = "",
        preferences: AppPreferences? = nil,
        preferencesStore: PreferencesStore? = PreferencesStore(),
        windowWidth: Double = 1280,
        sessionRegistry: SessionRegistry = .shared,
        libraryEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        application: RedEyeApplicationState? = nil
    ) {
        self.application = application
        self.libraryEnvironment = libraryEnvironment
        self.preferencesStore = preferencesStore
        self.sessionRegistry = sessionRegistry
        var loadedPreferences = (preferences ?? preferencesStore?.load() ?? AppPreferences()).clamped()
        if let application {
            loadedPreferences.customPiExecutablePath = application.executablePath
            loadedPreferences.extraSessionRoots = application.historyRoots
        }
        self.preferences = loadedPreferences
        self.windowWidth = windowWidth
        self.lastExplicitlyShownPanel = nil
        self.isTranscriptSearchPresented = false
        self.transcriptSearchQuery = ""
        self.conversationsSearchQuery = ""
        self.focusTarget = .composer
        self.focusRequestCounter = 0

        let executableURL = loadedPreferences.customPiExecutablePath.map { URL(fileURLWithPath: $0) }
        if draftText.isEmpty, !sessionRegistry.orderedHandles.isEmpty {
            let existingDrafts = sessionRegistry.orderedHandles.compactMap { handle in
                sessionRegistry.sessions[handle].map(Self.makeDraft(from:))
            }
            self.drafts = existingDrafts
            let preferredHandle = existingDrafts.last(where: { draft in
                guard let coordinator = sessionRegistry.sessions[draft.handle] else { return false }
                return coordinator.state.workerPhase != .dormant || !coordinator.draftText.isEmpty
            })?.handle ?? existingDrafts.last!.handle
            self.activeDraftHandle = preferredHandle
        } else {
            let initialDraft = DraftConversation(text: draftText)
            self.drafts = [initialDraft]
            self.activeDraftHandle = initialDraft.handle
            _ = sessionRegistry.coordinator(
                for: initialDraft.handle,
                workingDirectory: initialDraft.workspacePath.map { URL(fileURLWithPath: $0) },
                draftText: initialDraft.text,
                executableURL: executableURL
            )
        }
        sessionRegistry.setDisplayedSession(activeDraftHandle, forWindow: windowID)
    }

    deinit {
        let registry = sessionRegistry
        let id = windowID
        Task { @MainActor in
            registry.unregisterWindow(id)
        }
    }

    @discardableResult
    func presentInspector() -> WindowInspector {
        if let presentedInspector { return presentedInspector }
        let inspector = WindowInspector(currentContext: { [weak self] in self?.inspectorContext })
        presentedInspector = inspector
        return inspector
    }

    public var session: SessionCoordinator {
        if let session = sessionRegistry.sessions[activeDraftHandle] { return session }
        return sessionRegistry.coordinator(
            for: activeDraftHandle,
            workingDirectory: activeDraft?.workspacePath.map { URL(fileURLWithPath: $0) },
            draftText: activeDraft?.text ?? "",
            executableURL: preferences.customPiExecutablePath.map { URL(fileURLWithPath: $0) }
        )
    }

    var transcriptReading: TranscriptReadingState {
        if let reading = transcriptReadingStates[activeDraftHandle] { return reading }
        let reading = TranscriptReadingState()
        transcriptReadingStates[activeDraftHandle] = reading
        return reading
    }

    private static func makeDraft(from coordinator: SessionCoordinator) -> DraftConversation {
        let text = coordinator.draftText
        let title = coordinator.controls.sessionName
            ?? DraftConversation.defaultTitle(for: text)
        return DraftConversation(
            handle: coordinator.state.handle,
            text: text,
            title: title,
            workspacePath: coordinator.controls.workingDirectory?.path
        )
    }

    public var draftText: String {
        get { session.draftText }
        set {
            session.draftText = newValue
            updateActiveDraft { draft in
                draft.text = newValue
                draft.title = DraftConversation.defaultTitle(for: newValue)
            }
        }
    }

    public var selectedConversationTitle: String {
        get {
            let controls = session.controls
            if let title = controls.temporaryTitle ?? controls.sessionName { return title }
            if let file = controls.sessionFile, let row = discoveredRows[file.path] { return row.title }
            return activeDraft?.title ?? "New Conversation"
        }
        set {
            updateActiveDraft { draft in
                draft.title = newValue
                draft.updatedAt = Date()
            }
        }
    }

    var conversationActivity: String {
        let controls = session.controls
        if !controls.blockingDialogs.isEmpty { return "Needs Input" }
        switch controls.runPhase {
        case .working: return "Working"
        case .retrying: return "Retrying"
        case .compacting: return "Compacting"
        case .stopping: return "Stopping"
        case .interrupted: return "Interrupted"
        case .idle: return ""
        }
    }

    var navigationSubtitle: String {
        Self.formatNavigationSubtitle(
            workspacePath: selectedWorkspacePath,
            activity: conversationActivity,
            isStarting: session.controls.workerPhase == .starting
        )
    }

    nonisolated static func formatNavigationSubtitle(
        workspacePath: String?,
        activity: String,
        isStarting: Bool = false
    ) -> String {
        let workspaceLabel: String
        if let workspacePath, !workspacePath.isEmpty {
            workspaceLabel = NSString(string: workspacePath).abbreviatingWithTildeInPath
        } else {
            workspaceLabel = ""
        }

        let activityLabel: String
        if !activity.isEmpty {
            activityLabel = activity
        } else if isStarting {
            activityLabel = "Starting…"
        } else {
            activityLabel = ""
        }

        switch (workspaceLabel.isEmpty, activityLabel.isEmpty) {
        case (true, true):
            return ""
        case (false, true):
            return workspaceLabel
        case (true, false):
            return activityLabel
        case (false, false):
            return "\(workspaceLabel) · \(activityLabel)"
        }
    }

    var hasMissingWorkspace: Bool {
        let state = session.controls
        return state.needsExplicitResume && state.sessionFile != nil && !canResume
    }

    var shouldShowWorkspaceBanner: Bool {
        Self.shouldShowWorkspaceBanner(
            canResume: canResume,
            hasMissingWorkspace: hasMissingWorkspace,
            isTemporary: temporaryDrafts.contains(activeDraftHandle),
            workerPhase: session.controls.workerPhase
        )
    }

    nonisolated static func shouldShowWorkspaceBanner(
        canResume: Bool = false,
        hasMissingWorkspace: Bool,
        isTemporary: Bool,
        workerPhase: WorkerPhase
    ) -> Bool {
        _ = canResume
        return hasMissingWorkspace || isTemporary || workerPhase == .starting
    }

    public var selectedWorkspacePath: String? {
        get {
            session.controls.workingDirectory?.path
        }
        set {
            let coordinator = session
            coordinator.chooseWorkspace(newValue.map { URL(fileURLWithPath: $0, isDirectory: true) })
            let path = coordinator.controls.workingDirectory?.path
            presentedInspector?.select(inspectorContext)
            updateActiveDraft { draft in
                draft.workspacePath = path
                draft.updatedAt = Date()
            }
        }
    }

    private var activeDraft: DraftConversation? {
        drafts.first(where: { $0.handle == activeDraftHandle })
    }

    public var effectiveLayout: WindowLayoutResult {
        layout(atWidth: windowWidth)
    }

    func layout(atWidth width: Double) -> WindowLayoutResult {
        WindowLayoutPolicy.resolve(
            windowWidth: width,
            preferences: preferences,
            lastExplicitlyShownPanel: lastExplicitlyShownPanel
        )
    }

    public func toggleConversations() {
        let isCurrentlyVisible = effectiveLayout.conversations != .collapsed
        if isCurrentlyVisible {
            preferences.showConversations = false
            if lastExplicitlyShownPanel == .conversations {
                lastExplicitlyShownPanel = nil
            }
            if focusTarget == .conversations {
                focusTarget = .composer
                focusRequestCounter += 1
            }
        } else {
            preferences.showConversations = true
            lastExplicitlyShownPanel = .conversations
        }
        persistPreferences()
    }

    public func toggleSessionInfo() {
        let isCurrentlyVisible = effectiveLayout.sessionInfo != .collapsed
        if isCurrentlyVisible {
            preferences.showSessionInfo = false
            if lastExplicitlyShownPanel == .sessionInfo {
                lastExplicitlyShownPanel = nil
            }
            if focusTarget == .sessionInfo {
                focusTarget = .composer
                focusRequestCounter += 1
            }
        } else {
            preferences.showSessionInfo = true
            lastExplicitlyShownPanel = .sessionInfo
        }
        persistPreferences()
    }

    public func dismissOverlay(_ panel: PanelKind) {
        switch panel {
        case .conversations:
            preferences.showConversations = false
            if lastExplicitlyShownPanel == .conversations {
                lastExplicitlyShownPanel = nil
            }
            if focusTarget == .conversations {
                focusTarget = .composer
                focusRequestCounter += 1
            }
        case .sessionInfo:
            preferences.showSessionInfo = false
            if lastExplicitlyShownPanel == .sessionInfo {
                lastExplicitlyShownPanel = nil
            }
            if focusTarget == .sessionInfo {
                focusTarget = .composer
                focusRequestCounter += 1
            }
        }
        persistPreferences()
    }

    public func setGroupingMode(_ mode: ConversationGroupingMode) {
        preferences.groupingMode = mode
        persistPreferences()
    }

    public func newConversation() {
        if draftText.isEmpty, session.attachments.isEmpty, selectedWorkspacePath == nil, session.controls.workerPhase == .dormant {
            focusComposer()
            return
        }
        addConversation()
    }

    func newTemporaryConversation() {
        addConversation()
        temporaryDrafts.insert(activeDraftHandle)
    }

    private func addConversation() {
        let draft = DraftConversation()
        drafts.append(draft)
        _ = sessionRegistry.coordinator(
            for: draft.handle,
            workingDirectory: draft.workspacePath.map { URL(fileURLWithPath: $0) },
            draftText: draft.text,
            executableURL: preferences.customPiExecutablePath.map { URL(fileURLWithPath: $0) }
        )
        activeDraftHandle = draft.handle
        focusComposer()
    }

    public func selectDraft(_ handle: SessionHandle) {
        if let existing = sessionRegistry.sessions[handle], !drafts.contains(where: { $0.handle == handle }) {
            drafts.append(Self.makeDraft(from: existing))
        }
        guard drafts.contains(where: { $0.handle == handle }) else { return }
        activeDraftHandle = handle
        if let existing = sessionRegistry.sessions[handle],
           let file = existing.controls.sessionFile,
           !existing.ownsWorker,
           existing.controls.workerPhase == .dormant,
           !existing.controls.isReconcilingHistory {
            existing.previewSavedSession(sessionFile: file, workingDirectory: existing.controls.workingDirectory)
        }
        focusComposer()
    }

    func setDefaultDraftTitleIfNeeded(_ title: String) {
        guard !title.isEmpty, activeDraft?.title == "New Conversation" else { return }
        updateActiveDraft { draft in
            if draft.title == "New Conversation" {
                draft.title = title
            }
        }
    }

    func choosePiExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Choose Pi Executable"
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let executable = panel.url else { return }
        preferences.customPiExecutablePath = executable.path
        application?.executablePath = executable.path
        persistPreferences()
        sessionRegistry.chooseExecutable(executable)
    }

    var hasUnsentDrafts: Bool {
        sessionRegistry.hasUnsentDrafts
    }

    func ensureWorkspace() -> Bool {
        if selectedWorkspacePath == nil {
            guard let directory = pickWorkspace() else { return false }
            selectedWorkspacePath = directory.path
        }
        return selectedWorkspacePath != nil
    }

    public func chooseWorkspace() {
        guard canChooseWorkspace, let directory = pickWorkspace() else { return }
        selectProjectFolder(directory)
    }

    func selectProjectFolder(_ directory: URL) {
        guard canChooseWorkspace, workspaceDirectoryExists(directory) else { return }
        explicitlyOpenedWorkspace = activeDraftHandle
        selectedWorkspacePath = directory.path
        focusComposer()
    }

    nonisolated static func recentWorkspaceFolders(
        discoveredRows: [LibraryConversationRow],
        sessions: [LibrarySessionSummary],
        recentReferences: [String],
        existingDirectory: (URL) -> URL?
    ) -> [URL] {
        var foldersBySession: [String: URL] = [:]
        var candidates: [(directory: URL, activity: Date)] = []
        for row in discoveredRows where !row.hasMissingWorkspace {
            guard let directory = row.workingDirectory else { continue }
            if let file = row.sessionFile { foldersBySession[file.path] = directory }
            candidates.append((directory, row.lastUpdated))
        }
        for session in sessions {
            guard let directory = session.directory else { continue }
            if let file = session.file { foldersBySession[file.path] = directory }
            candidates.append((directory, session.lastActivity ?? session.createdAt))
        }
        let orderedCandidates = candidates.sorted {
            if $0.activity != $1.activity { return $0.activity > $1.activity }
            return $0.directory.path < $1.directory.path
        }
        let ranked = recentReferences.compactMap { foldersBySession[$0] } + orderedCandidates.map(\.directory)

        var checkedPaths: Set<String> = []
        var uniqueFolders: Set<String> = []
        var folders: [URL] = []
        for directory in ranked {
            guard checkedPaths.insert(directory.path).inserted else { continue }
            guard let canonical = existingDirectory(directory), uniqueFolders.insert(canonical.path).inserted else { continue }
            folders.append(canonical)
            if folders.count == 4 { break }
        }
        return folders
    }

    nonisolated static func existingWorkspaceFolder(_ directory: URL) -> URL? {
        let canonical = directory.standardizedFileURL.resolvingSymlinksInPath()
        return workspaceDirectoryExists(canonical) ? canonical : nil
    }

    private func pickWorkspace() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose Project Folder"
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    @discardableResult
    public func openSavedSession(sessionFile: URL, workingDirectory: URL) -> SessionCoordinator {
        let executableURL = preferences.customPiExecutablePath.map { URL(fileURLWithPath: $0) }
        let coordinator = sessionRegistry.openSavedSession(
            sessionFile: sessionFile,
            workingDirectory: workingDirectory,
            executableURL: executableURL
        )
        if !drafts.contains(where: { $0.handle == coordinator.state.handle }) {
            drafts.append(Self.makeDraft(from: coordinator))
        }
        activeDraftHandle = coordinator.state.handle
        focusComposer()
        return coordinator
    }

    public func openConversation() async {
        let panel = NSOpenPanel()
        panel.title = "Open Pi Conversation"
        if let type = UTType(filenameExtension: "jsonl") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        let file = SessionRegistry.canonicalSessionFileURL(selected)
        let identity = LibrarySessionIdentity.saved(profileRoot: file.deletingLastPathComponent().path, canonicalFilePath: file.path)
        let row = LibraryConversationRow(identity: identity, sessionFile: file, title: file.lastPathComponent,
                                         status: .saved, lastUpdated: .distantPast)
        await activateLibraryRow(row)
    }

    nonisolated static func recordedWorkspace(for sessionFile: URL) -> URL? {
        guard let cwd = sessionHeader(for: sessionFile)?["cwd"]?.stringValue, cwd.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: cwd, isDirectory: true)
    }

    nonisolated static func sessionHeader(for sessionFile: URL) -> JSONValue? {
        guard let handle = try? FileHandle(forReadingFrom: sessionFile) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 16_384), let end = bytes.firstIndex(of: 10),
              let header = try? JSONDecoder().decode(JSONValue.self, from: bytes.prefix(upTo: end)),
              header["type"]?.stringValue == "session" else { return nil }
        return header
    }

    public func copyLastReply() async {
        guard let reply = await session.copyLastReply(), !reply.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reply, forType: .string)
    }

    public func updatePanelWidth(panel: PanelKind, width: Double) {
        guard width.isFinite else { return }
        let clampedWidth: Double
        switch panel {
        case .conversations:
            clampedWidth = min(
                max(width, AppPreferences.conversationsWidthRange.lowerBound),
                AppPreferences.conversationsWidthRange.upperBound
            )
            guard abs(preferences.conversationsWidth - clampedWidth) > 0.001 else { return }
            preferences.conversationsWidth = clampedWidth
        case .sessionInfo:
            clampedWidth = min(
                max(width, AppPreferences.sessionInfoWidthRange.lowerBound),
                AppPreferences.sessionInfoWidthRange.upperBound
            )
            guard abs(preferences.sessionInfoWidth - clampedWidth) > 0.001 else { return }
            preferences.sessionInfoWidth = clampedWidth
        }
        persistPreferences()
    }

    private func updateActiveDraft(_ mutate: (inout DraftConversation) -> Void) {
        if let index = drafts.firstIndex(where: { $0.handle == activeDraftHandle }) {
            mutate(&drafts[index])
        } else {
            var freshDraft = DraftConversation(handle: activeDraftHandle)
            mutate(&freshDraft)
            drafts.append(freshDraft)
        }
    }

    public func focusComposer() {
        focusTarget = .composer
        focusRequestCounter += 1
    }

    public func findInConversation() {
        isTranscriptSearchPresented = true
        findRequest += 1
    }

    public func searchConversations() {
        if effectiveLayout.conversations == .collapsed {
            preferences.showConversations = true
            lastExplicitlyShownPanel = .conversations
            persistPreferences()
        }
        focusTarget = .conversations
        focusRequestCounter += 1
    }

    private func reconcileFocusAfterLayoutChange() {
        let layout = effectiveLayout
        if focusTarget == .conversations && layout.conversations == .collapsed {
            focusTarget = .composer
            focusRequestCounter += 1
        } else if focusTarget == .sessionInfo && layout.sessionInfo == .collapsed {
            focusTarget = .composer
            focusRequestCounter += 1
        }
    }

    func persistPreferences() {
        guard let preferencesStore else { return }
        var snapshot = preferences
        if let application {
            snapshot.customPiExecutablePath = application.executablePath
            snapshot.extraSessionRoots = application.historyRoots
        }
        try? preferencesStore.save(snapshot)
    }
}

private struct WindowStateFocusedValueKey: FocusedValueKey {
    typealias Value = WindowState
}

public extension FocusedValues {
    var windowState: WindowState? {
        get { self[WindowStateFocusedValueKey.self] }
        set { self[WindowStateFocusedValueKey.self] = newValue }
    }
}
