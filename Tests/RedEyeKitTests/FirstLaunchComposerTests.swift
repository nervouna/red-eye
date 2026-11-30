import Foundation
import Testing
@testable import RedEyeKit

@MainActor
struct FirstLaunchComposerTests {
    @Test func offlineCatalogCombinesEffectiveSettingsAndLocalModels() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let agent = root.appending(path: "agent")
        let workspace = root.appending(path: "workspace")
        let project = workspace.appending(path: ".pi")
        for directory in [agent, project] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data(#"{"defaultProvider":"local","defaultModel":"global","defaultThinkingLevel":"medium","enabledModels":["local/global"]}"#.utf8)
            .write(to: agent.appending(path: "settings.json"))
        try Data(#"{"defaultModel":"project","defaultThinkingLevel":"high","enabledModels":["local/project","remote/org/model","remote/org/model","remote/*","unqualified"]}"#.utf8)
            .write(to: project.appending(path: "settings.json"))
        try Data(#"{"providers":{"local":{"models":[{"id":"local-model","name":"Local Model"},{"id":"project","name":"Project Model"}]}},"ignored":true}"#.utf8)
            .write(to: agent.appending(path: "models.json"))
        let environment = ["PI_CODING_AGENT_DIR": agent.path]
        let global = OfflineModelCatalog.load(workspace: nil, environment: environment, homeDirectory: root)
        #expect(global.defaultModel?.id == "local/global")
        #expect(global.defaultThinkingLevel == .medium)

        var launches = 0
        let session = SessionCoordinator(state: .init(workingDirectory: workspace)) { _, _ in
            launches += 1
            throw CancellationError()
        }
        await session.refreshOfflineOptions(environment: environment)
        let catalog = session.offlineOptions
        #expect(catalog.defaultModel?.id == "local/project")
        #expect(catalog.defaultThinkingLevel == .high)
        #expect(Set(catalog.models.map(\.id)) == ["local/project", "local/local-model", "remote/org/model"])
        #expect(catalog.models.count == 3)
        #expect(session.presentedModelLabel == "Project Model")
        #expect(session.presentedThinkingLevel == .high)
        #expect(launches == 0)
    }

    @Test func malformedProjectMetadataFallsBackToDefaultAgentDirectory() throws {
        let home = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: home) }
        let agent = home.appending(path: ".pi/agent")
        let workspace = home.appending(path: "workspace")
        let project = workspace.appending(path: ".pi")
        for directory in [agent, project] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data(#"{"defaultProvider":"local","defaultModel":"configured","defaultThinkingLevel":"not-a-level"}"#.utf8)
            .write(to: agent.appending(path: "settings.json"))
        try Data("not JSON".utf8).write(to: project.appending(path: "settings.json"))
        try Data("not JSON".utf8).write(to: agent.appending(path: "models.json"))
        let catalog = OfflineModelCatalog.load(workspace: workspace, environment: [:], homeDirectory: home)
        #expect(catalog.models.map(\.id) == ["local/configured"])
        #expect(catalog.defaultThinkingLevel == .medium)
        #expect(SessionCoordinator().presentedModelLabel == "Default Model")
    }

    @Test func recentFoldersUseKnownReferencesAndActivityWithoutFindingUnlistedFolders() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["Recent", "Live", "Newest", "Next", "Overflow", "Unlisted"]
        let directories = names.map { root.appending(path: $0, directoryHint: .isDirectory) }
        for directory in directories {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let alias = root.appending(path: "Alias", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: directories[0])
        let regularFile = root.appending(path: "not-a-folder")
        try Data().write(to: regularFile)
        let missing = root.appending(path: "Missing", directoryHint: .isDirectory)
        let candidates = [directories[0], missing, regularFile, alias, directories[2], directories[3], directories[4]]
        let now = Date()
        let rows = candidates.enumerated().map { index, directory in
            let file = root.appending(path: "history-\(index).jsonl")
            return LibraryConversationRow(identity: .saved(profileRoot: root.path, canonicalFilePath: file.path),
                                          sessionFile: file, workingDirectory: directory, title: "Conversation", status: .saved,
                                          lastUpdated: now.addingTimeInterval(Double(-index)))
        }
        let live = LibrarySessionSummary(.init(workingDirectory: directories[1]), createdAt: now, lastActivity: now,
                                         hasWorker: false)
        let recent = [rows[3].sessionFile?.path, root.appending(path: "unread.jsonl").path].compactMap { $0 }
        var checked: [URL] = []
        let folders = WindowState.recentWorkspaceFolders(discoveredRows: rows, sessions: [live], recentReferences: recent) { directory in
            checked.append(directory)
            return WindowState.existingWorkspaceFolder(directory)
        }
        #expect(folders.map(\.path) == Array(directories.prefix(4)).map(\.path))
        #expect(Set(checked) == [alias, directories[0], directories[1], missing, regularFile, directories[2], directories[3]])
    }

    @Test func workspaceStartersOpenCompletionsWithoutOverwritingExistingText() {
        let directory = URL(fileURLWithPath: "/workspace")
        let files = ComposerStarter.files.inserting(into: "🐾 path", cursorOffset: 3)
        #expect(files.text == "🐾 @ path")
        #expect(ComposerPopoversView.Completion.active(in: files.text, cursorOffset: files.cursor, directory: directory) ==
            .path(text: "🐾 @ path", cursor: 4, directory: directory, query: ""))

        let commands = ComposerStarter.commands.inserting(into: "existing draft", cursorOffset: nil)
        #expect(commands.text == "/ existing draft")
        #expect(ComposerPopoversView.Completion.active(in: commands.text, cursorOffset: commands.cursor, directory: directory) ==
            .slash(query: "/"))

        let shell = ComposerStarter.shell.inserting(into: commands.text, cursorOffset: commands.cursor)
        #expect(shell.text == "! existing draft")
        #expect(ComposerPopoversView.Completion.active(in: shell.text, cursorOffset: shell.cursor, directory: directory) ==
            .shell(text: shell.text, cursor: 1))
    }

    @Test func restoreAndDismissNeverSubmitOrDiscardTheExistingDraft() {
        var state = SessionState(workingDirectory: FileManager.default.temporaryDirectory, draftText: "My edits")
        state.queue = QueueState(steering: ["Still pending"], recoveredQueueText: ["First", "Second\nline"])
        var launches = 0
        let session = SessionCoordinator(state: state) { _, _ in
            launches += 1
            throw CancellationError()
        }
        session.resolveRecoveredQueue(restore: true)
        #expect(session.draftText == "My edits\n\nFirst\n\nSecond\nline")
        #expect(session.controls.queue.recoveredQueueText.isEmpty)
        #expect(session.controls.queue.steering == ["Still pending"])
        session.resolveRecoveredQueue(restore: true)
        #expect(session.draftText == "My edits\n\nFirst\n\nSecond\nline")

        let discarded = SessionCoordinator(state: state)
        discarded.resolveRecoveredQueue(restore: false)
        #expect(discarded.draftText == "My edits")
        #expect(discarded.controls.queue.recoveredQueueText.isEmpty)
        #expect(launches == 0)
    }

    @Test func deliveryCopyMakesUnconfirmedAndRejectedMessagesDistinct() {
        #expect(ComposerDeliveryCopy.error(submission: .unknownOutcome("EPIPE"), lastError: nil) ==
            "Connection interrupted before delivery was confirmed. Your message is still in the box so you can review before sending again.")
        #expect(ComposerDeliveryCopy.error(submission: .rejected("missing API key"), lastError: nil) ==
            "Your message wasn’t sent. Set up a model and provider in Pi, then try again. Your draft is still in the box.")
        #expect(ComposerDeliveryCopy.error(submission: .rejected("extension veto"), lastError: nil) ==
            "Your message wasn’t sent. Your draft is still in the box so you can review it and try again.")
        #expect(ComposerDeliveryCopy.error(submission: .idle, lastError: nil) == nil)
    }

    @Test func extensionSelectionKeepsExactValuesThroughSearchAndKeyboardNavigation() throws {
        let six = ["First", "Second", "São Paulo", "Oslo", " Oslo ", "Paris"]
        #expect(!ExtensionSelectOptions(six).showsSearch)
        let options = ExtensionSelectOptions(six + ["Berlin"])
        #expect(options.showsSearch)
        #expect(PickerOption.matching(options.rows, query: "  sao ").map(\.title) == ["São Paulo"])
        let matches = PickerOption.matching(options.rows, query: "OSLO")
        #expect(matches.map(\.title) == ["Oslo", " Oslo "])
        let last = try #require(PickerOption.moving(in: matches, from: nil, by: -1))
        #expect(options.value(for: last) == " Oslo ")
        let first = try #require(PickerOption.moving(in: matches, from: last, by: 1))
        #expect(options.value(for: first) == "Oslo")
        #expect(PickerOption.moving(in: [], from: first, by: 1) == nil)
    }

    @Test func emptyWelcomeStageGatesRecentFoldersAndScrollViewOnStateAndHeight() {
        let registry = SessionRegistry()
        let window = WindowState(preferencesStore: nil, sessionRegistry: registry)
        #expect(window.libraryEnvironment == nil)
        #expect(!EmptyConversationView.hasRecentFolderCandidates(for: window))
        #expect(!EmptyConversationView.usesScrollView(directory: nil, hasCandidates: false, availableHeight: 0))
        #expect(!EmptyConversationView.usesScrollView(directory: nil, hasCandidates: false, availableHeight: 600))
        #expect(EmptyConversationView.usesScrollView(directory: nil, hasCandidates: false, availableHeight: 280))
        #expect(EmptyConversationView.usesScrollView(directory: URL(fileURLWithPath: "/tmp"), hasCandidates: false, availableHeight: 600))
        #expect(EmptyConversationView.usesScrollView(directory: nil, hasCandidates: true, availableHeight: 600))
        #expect(!EmptyConversationView.usesScrollView(
            directory: nil,
            hasCandidates: false,
            availableHeight: EmptyConversationView.availableHeight(forWindowHeight: 800)
        ))
        #expect(EmptyConversationView.usesScrollView(
            directory: nil,
            hasCandidates: false,
            availableHeight: EmptyConversationView.availableHeight(forWindowHeight: 320)
        ))
        #expect(EmptyConversationView.availableHeight(forWindowHeight: 0) == 0)

        window.preferences.recentReferences = ["/tmp/session.jsonl"]
        #expect(EmptyConversationView.hasRecentFolderCandidates(for: window))
        window.preferences.recentReferences = []
        #expect(!EmptyConversationView.hasRecentFolderCandidates(for: window))

        window.selectedWorkspacePath = FileManager.default.temporaryDirectory.path
        #expect(EmptyConversationView.hasRecentFolderCandidates(for: window))
    }

    private func temporaryFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
