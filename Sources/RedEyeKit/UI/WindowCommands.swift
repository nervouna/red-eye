import AppKit
import SwiftUI

enum WindowPresentation: String, Identifiable {
    case tree, fork, messages, compact, diagnostics, handoff, auth, commands, shell, draftEditor, transcriptOutput

    var id: Self { self }
}

struct DisplayedBinding: Equatable {
    let handle: SessionHandle
    let generation: WorkerGeneration
    let sessionID: String?
    let file: URL?
    let workspace: URL?
}

struct ContextRefreshKey: Equatable {
    let handle: SessionHandle
    let ready: Bool
    let revision: Int

    @MainActor init(_ session: SessionCoordinator) {
        handle = session.librarySummary.handle
        ready = session.canRefreshContext
        revision = session.contextRevision
    }
}

struct ToolExpansion: Equatable {
    var revision = 0
    var expanded = false
}

enum TranscriptDestination {
    case latest, nextPrompt, previousPrompt, nextMatch, previousMatch
}

struct TranscriptNavigation: Equatable {
    let destination: TranscriptDestination
    let id = UUID()
}

extension WindowState {
    func navigateTranscript(_ destination: TranscriptDestination) {
        transcriptNavigation = TranscriptNavigation(destination: destination)
    }

    var bindingIdentity: DisplayedBinding {
        let session = session
        return DisplayedBinding(handle: activeDraftHandle, generation: session.state.generation,
                                sessionID: session.librarySummary.id, file: session.controls.sessionFile,
                                workspace: session.controls.workingDirectory)
    }

    var canBrowseTree: Bool { canInspectPi }
    var canResume: Bool { session.needsExplicitResume && workspaceExists }
    var canResumeFromMenu: Bool {
        if let row = menuLibraryRow, !isSelected(row) { return !row.isMissingFile }
        return canResume
    }
    var canRestartIdleWorker: Bool { canModifyBinding && session.controls.sessionFile != nil }

    var selectedTranscriptRow: TimelineRow? {
        guard let transcriptSelection else { return nil }
        return session.transcript.rows.first { $0.id == transcriptSelection }
    }

    func openParentConversation() async {
        guard let current = session.controls.sessionFile else { return }
        let binding = bindingIdentity
        let parentPath = await Task.detached(priority: .userInitiated) {
            Self.sessionHeader(for: current)?["parentSession"]?.stringValue
        }.value
        guard bindingIdentity == binding else { return }
        guard let parentPath, parentPath.hasPrefix("/"), FileManager.default.fileExists(atPath: parentPath) else {
            composerError = "No saved parent conversation could be located."
            return
        }
        let parent = SessionRegistry.canonicalSessionFileURL(URL(fileURLWithPath: parentPath))
        let identity = LibrarySessionIdentity.saved(profileRoot: parent.deletingLastPathComponent().path, canonicalFilePath: parent.path)
        let row = LibraryConversationRow(identity: identity, sessionFile: parent, title: parent.lastPathComponent,
                                         status: .saved, lastUpdated: .distantPast)
        await activateLibraryRow(row)
    }

    var menuLibraryRow: LibraryConversationRow? {
        let rows = libraryRows
        if effectiveLayout.conversations != .collapsed, let libraryTarget,
           let row = rows.first(where: { $0.id == libraryTarget }) { return row }
        return rows.first { isSelected($0) }
    }

    func resumeDisplayedConversation() {
        guard canResume, let file = session.controls.sessionFile, let directory = session.controls.workingDirectory else { return }
        session.resumeSavedSession(sessionFile: file, workingDirectory: directory)
    }

    func continueLatest() async {
        if libraryRows.allSatisfy({ $0.sessionFile == nil || $0.isMissingFile }) {
            if effectiveLayout.conversations == .collapsed { toggleConversations() }
            await discoverLibrary()
        }
        guard let row = libraryRows.filter({ $0.sessionFile != nil && !$0.isMissingFile }).max(by: {
            $0.lastUpdated < $1.lastUpdated
        }) else {
            composerError = "No saved conversation found. Add a history folder or open a session file."
            return
        }
        await activateLibraryRow(row)
    }

    func refreshContext() {
        guard session.canRefreshContext else { return }
        runSessionAction { try await self.refreshContext(for: $0) }
    }

    func refreshContext(for target: SessionCoordinator) async throws {
        let key = ContextRefreshKey(target)
        guard key.ready, !Task.isCancelled else { return }
        if let current = contextRefreshTask, current.key == key {
            try await current.task.value
            return
        }
        contextRefreshTask?.task.cancel()
        let task = Task { try await target.updateContextUsage() }
        contextRefreshTask = (key, task)
        defer {
            if contextRefreshTask?.key == key { contextRefreshTask = nil }
        }
        try await task.value
    }

    func refreshSmallContext(for target: SessionCoordinator) async {
        guard target.canRefreshContext else { return }
        if let file = target.controls.sessionFile {
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 256 * 1024 else { return }
        } else if target.transcript.authoritativeRows.count > 100 {
            return
        }
        try? await refreshContext(for: target)
    }

    func setAutoCompaction(_ enabled: Bool) {
        runSessionAction { try await $0.setAutoCompaction(enabled) }
    }

    func runSessionAction(_ action: @escaping (SessionCoordinator) async throws -> Void) {
        guard canInspectPi else { return }
        let target = session
        let binding = bindingIdentity
        Task {
            guard bindingIdentity == binding else { return }
            await runComposerAction(on: target) { try await action(target) }
        }
    }

    func browseTree() {
        guard canBrowseTree else {
            composerError = "Start or resume a conversation before browsing its tree."
            return
        }
        presentation = .tree
    }

    func forkInAnotherDirectory(file: URL, locating: Bool = false) {
        let title = locating ? "Locate Missing Workspace" : "Fork in Another Directory"
        let binding = bindingIdentity
        guard let directory = chooseDirectory(title: title), bindingIdentity == binding else { return }
        presentHandoff(.forkWorkspace(source: file), directory: directory)
    }

    func restartIdleWorker() async {
        let target = session
        let binding = bindingIdentity
        guard canRestartIdleWorker, let file = binding.file, let directory = binding.workspace else { return }
        guard confirm("Restart Idle Worker?", detail: "Reload Pi resources for \(selectedConversationTitle). This discards the current extension runtime.",
                      button: "Restart Worker"), bindingIdentity == binding, canRestartIdleWorker else { return }
        await target.shutdown()
        guard bindingIdentity == binding, !target.ownsWorker else { return }
        target.resumeSavedSession(sessionFile: file, workingDirectory: directory)
    }

    func endWorker() async {
        guard let row = menuLibraryRow, let target = libraryCoordinator(row), target.ownsWorker else { return }
        let generation = target.state.generation
        guard confirm("End Worker?", detail: "Ending the worker for \(row.title) stops active work and discards its extension runtime.",
                      button: "End Worker"), target.state.generation == generation else { return }
        await target.shutdown()
    }

    func renameMenuConversation() async {
        guard let row = menuLibraryRow else { return }
        let field = NSTextField(string: row.hasExplicitName ? row.title : "")
        field.frame.size.width = 280
        let alert = NSAlert()
        alert.messageText = "Rename \(row.title)"
        alert.informativeText = row.hasActiveWorker ? "Enter a name for this conversation." : "Pi will resume the saved conversation to write its name."
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if !row.hasActiveWorker { await activateLibraryRow(row) }
        guard let target = libraryCoordinator(row), target.controls.workerPhase == .ready else { return }
        await runComposerAction(on: target) { try await target.renameSession(name) }
    }

    func trashMenuConversation() {
        guard let row = menuLibraryRow, let file = row.sessionFile, !row.hasActiveWorker,
              confirm("Move Conversation to Trash?", detail: "Move \(row.title) (\(file.lastPathComponent)) to Trash?",
                      button: "Move to Trash") else { return }
        trashLibraryFile(row)
    }

    func replaceSession() {
        guard canModifyBinding else { return }
        let binding = bindingIdentity
        let panel = NSOpenPanel()
        panel.title = "Replace Session in This Worker"
        guard panel.runModal() == .OK, let file = panel.url, bindingIdentity == binding, canModifyBinding,
              Self.recordedWorkspace(for: file)?.resolvingSymlinksInPath().path == binding.workspace?.resolvingSymlinksInPath().path,
              sessionRegistry.coordinator(forSessionFile: file)?.ownsWorker != true else {
            if panel.url != nil { composerError = "Choose a closed session in this worker's workspace." }
            return
        }
        runSessionAction { try await $0.switchSessionInWorker(sessionPath: file.path) }
    }

    func attachFilesFromMenu() {
        let target = session
        let binding = bindingIdentity
        let files = chooseComposerFiles(insertPaths: false)
        guard bindingIdentity == binding, !files.isEmpty else { return }
        Task { await attachComposerFiles(files, to: target) }
    }

    func showSettings(_ tab: SettingsTab) {
        application?.keyWindow = self
        application?.settingsTab = tab
        settingsRequest += 1
    }

    func setAllToolResultsExpanded(_ expanded: Bool) {
        toolExpansion = ToolExpansion(revision: toolExpansion.revision + 1, expanded: expanded)
    }

    func showReleaseNotes() async {
        guard let application else { return }
        do {
            let resolved = try await application.resolvePi()
            var folder = resolved.executableURL.resolvingSymlinksInPath().deletingLastPathComponent()
            for _ in 0..<5 {
                let candidate = folder.appending(path: "CHANGELOG.md")
                let manifest = folder.appending(path: "package.json")
                if FileManager.default.fileExists(atPath: candidate.path),
                   let data = try? Data(contentsOf: manifest),
                   let package = try? JSONDecoder().decode(JSONValue.self, from: data),
                   package["name"]?.stringValue == "@earendil-works/pi-coding-agent" {
                    NSWorkspace.shared.open(candidate)
                    return
                }
                folder.deleteLastPathComponent()
            }
            composerError = "Installed Pi release notes could not be located."
        } catch {
            composerError = error.localizedDescription
        }
    }
}

@MainActor
private func confirm(_ title: String, detail: String, button: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: button)
    alert.addButton(withTitle: "Cancel")
    return alert.runModal() == .alertFirstButtonReturn
}

struct WindowSheet: View {
    let window: WindowState
    let presentation: WindowPresentation
    let session: SessionCoordinator

    var body: some View {
        switch presentation {
        case .tree: SessionTreeBrowserView(window: window, session: session)
        case .fork: ForkPickerSheet(window: window, session: session)
        case .messages: MessagesSheet(session: session)
        case .compact: InstructionsSheet(window: window, shell: false)
        case .shell: InstructionsSheet(window: window, shell: true)
        case .handoff:
            if let handoff = window.handoff { TerminalHandoffView(handoff: handoff) }
        case .diagnostics:
            if let application = window.application { DiagnosticsView(application: application, generation: session.state.generation) }
        case .auth:
            if let application = window.application {
                AuthStatusView(application: application,
                               directory: session.controls.workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser,
                               provider: session.selectedModel?["provider"]?.stringValue)
            }
        case .commands: PiCommandsSheet(window: window, session: session)
        case .draftEditor: ExternalDraftEditor(window: window)
        case .transcriptOutput:
            if let row = window.selectedTranscriptRow {
                TranscriptOutputSheet(row: row, rows: session.transcript.rows, tools: session.transcript.tools)
            }
        }
    }
}

private struct ExternalDraftEditor: View {
    let window: WindowState
    @Environment(\.dismiss) private var dismiss
    @State private var file: URL?
    @State private var binding: DisplayedBinding?
    @State private var original = ""
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Edit Draft in External Editor").font(.headline)
            Text("Save the temporary text file in your editor, then import it. Nothing is sent to Pi.")
            if let status { Text(status).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Import Draft") { importDraft() }.disabled(file == nil)
            }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear { openDraft() }
        .onDisappear {
            if let file { try? FileManager.default.removeItem(at: file) }
        }
    }

    private func openDraft() {
        guard file == nil else { return }
        binding = window.bindingIdentity
        original = window.draftText
        let destination = FileManager.default.temporaryDirectory.appending(path: "Red Eye Draft \(UUID().uuidString).txt")
        do {
            try Data(original.utf8).write(to: destination, options: .withoutOverwriting)
            file = destination
            if !NSWorkspace.shared.open(destination) { status = "No default text editor could open the draft." }
        } catch { status = "Could not create a temporary draft file." }
    }

    private func importDraft() {
        guard binding == window.bindingIdentity, window.draftText == original else {
            status = "The conversation or draft changed. Nothing was replaced."
            return
        }
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else {
            status = "Could not read the edited draft."
            return
        }
        defer { try? handle.close() }
        let limit = 1024 * 1024
        let data = (try? handle.read(upToCount: limit + 1)) ?? Data()
        guard data.count <= limit, let updated = String(data: data, encoding: .utf8) else {
            status = "The edited draft must be UTF-8 and at most 1 MiB."
            return
        }
        window.draftText = updated
        dismiss()
        window.focusComposer()
    }
}

private struct TranscriptOutputSheet: View {
    let row: TimelineRow
    let rows: [TimelineRow]
    let tools: [String: ToolCallItem]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Transcript Output").font(.headline)
            ScrollView {
                Text(verbatim: output.isEmpty ? "No text output" : output)
                    .textSelection(.enabled).font(.body.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Copy") { copyToPasteboard(output) }.disabled(output.isEmpty)
                Spacer()
                Button("Done") { dismiss() }
            }
        }
        .padding(16)
        .frame(width: 620, height: 420)
    }

    private var output: String {
        transcriptOutputText(for: row, rows: rows, tools: tools)
    }
}

func transcriptOutputText(for row: TimelineRow, rows: [TimelineRow], tools: [String: ToolCallItem]) -> String {
    if case let .assistant(blocks, _, _, _) = row.content {
        var results: [String: TimelineRow] = [:]
        for candidate in rows {
            if case let .toolResult(id, _, _, _, _) = candidate.content, !id.isEmpty {
                results[id] = candidate
            }
        }
        let outputs = blocks.compactMap { block -> String? in
            guard case let .toolCall(_, id, _, _, _) = block else { return nil }
            if !id.isEmpty, let result = results[id] {
                return result.copyableText
            }
            return tools[id]?.output
        }.filter { !$0.isEmpty }
        if !outputs.isEmpty { return outputs.joined(separator: "\n\n") }
    }
    return row.copyableText
}

private struct MessagesSheet: View {
    let session: SessionCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [JSONValue] = []
    @State private var status = "Loading…"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Current Messages").font(.headline)
            Text("Pi's current agent messages, not the final provider request or the full session tree.")
                .foregroundStyle(.secondary)
            if messages.isEmpty { Text(status) }
            List(Array(messages.enumerated()), id: \.offset) { index, message in
                let title = message["role"]?.stringValue ?? "Message"
                DisclosureGroup(title) {
                    Text(verbatim: messageText(message, index: index)).textSelection(.enabled)
                }
            }
            Button("Done") { dismiss() }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(16)
        .frame(width: 620, height: 420)
        .task {
            do {
                let result = try await session.loadCurrentMessages()
                if !Task.isCancelled { messages = result; status = "No current messages" }
            } catch {
                if !Task.isCancelled { status = "Messages unavailable. The RPC record may exceed the read limit." }
            }
        }
    }

    private func messageText(_ message: JSONValue, index: Int) -> String {
        let blocks = TimelineMessageParser.parseContentBlocks(message["content"], rowKey: "context-\(index)")
        let lines = blocks.map { block in
            switch block {
            case let .text(_, text), let .thinking(_, text): text
            case .image: "[Image]"
            case let .toolCall(_, _, name, arguments, _): "\(name): \(arguments)"
            }
        }
        if !lines.isEmpty { return lines.joined(separator: "\n") }
        return message["summary"]?.stringValue ?? message["output"]?.stringValue ?? "No displayable content"
    }
}

private struct InstructionsSheet: View {
    let window: WindowState
    let shell: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var exclude = false
    @State private var binding: DisplayedBinding?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(shell ? "Run Shell Command" : "Compact with Instructions").font(.headline)
            TextField(shell ? "Command" : "Optional instructions", text: $input, axis: .vertical).lineLimit(3...6)
            if shell { Toggle("Exclude output from model context", isOn: $exclude) }
            else { Text("Manual compaction can incur model token costs.").foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button(shell ? "Run" : "Compact") {
                    guard binding == window.bindingIdentity else { return }
                    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
                    if shell { window.session.runDirectShell(trimmed, excludeFromContext: exclude) }
                    else if window.canModifyBinding {
                        window.runSessionAction { _ = try await $0.compact(instructions: trimmed.isEmpty ? nil : trimmed) }
                    }
                    dismiss()
                }
                .disabled(shell ? input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : !window.canModifyBinding)
            }
        }
        .padding(16)
        .frame(width: 420)
        .onAppear { binding = window.bindingIdentity }
    }
}

private struct PiCommandsSheet: View {
    let window: WindowState
    let session: SessionCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var palette = SlashCommandPalette()
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Run Command").font(.headline)
            TextField("Filter commands", text: $query)
            if let status { Text(status).foregroundStyle(.secondary) }
            List(palette.entries.filter { query.isEmpty || $0.slashName.localizedStandardContains(query) }) { entry in
                Button {
                    window.selectSlashEntry(entry, replacingDraft: false)
                    if window.presentation == .commands { window.presentation = nil }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.slashName).font(.headline)
                        if let description = entry.description { Text(description).foregroundStyle(.secondary) }
                    }
                }
                .buttonStyle(.plain)
            }
            Button("Done") { dismiss() }
        }
        .padding(16)
        .frame(width: 480, height: 420)
        .task {
            guard session.controls.workerPhase == .ready else {
                status = "Resume to discover installed Pi commands."
                return
            }
            do {
                let commands = try await session.loadSlashCommands()
                if !Task.isCancelled { palette = SlashCommandPalette(discoveredCommands: commands) }
            } catch {
                if !Task.isCancelled { status = "Installed Pi commands unavailable." }
            }
        }
    }
}
