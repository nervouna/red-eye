import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ComposerPicker: String, Identifiable {
    case model, thinking, fork
    var id: String { rawValue }
}

struct ConcurrentSubmission: Identifiable {
    let id = UUID()
    let handle: SessionHandle
    let directory: URL
    let draft: String
    let attachments: [ComposerAttachment]
    let steering: Bool
    let prompt: String?
    let conflicts: [SameWorkingTreeWarning]
}

extension WindowState {
    var canSendComposer: Bool {
        session.canSubmit && (!draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !session.attachments.isEmpty)
    }

    func submitDraft() { routeComposerSubmission(steering: false) }

    func routeComposerSubmission(steering: Bool, palette: SlashCommandPalette = SlashCommandPalette()) {
        composerError = nil
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace).first
        if let chosen = explicitPiSlash, let token, token == chosen, !requiresTerminal(chosen),
           palette.entries.contains(where: { $0.slashName == chosen && $0.nativeAction == nil && $0.handoffAction == nil }) {
            sendComposer(steering: steering, prompt: trimmed)
            return
        }
        explicitPiSlash = nil
        switch palette.resolveSubmission(input: draftText) {
        case let .nativeAction(action, arguments):
            runNativeSlash(action, arguments: arguments)
        case let .terminalHandoff(action, _):
            showTerminalHandoff(action.rawValue)
        case let .unsupportedTUIOnly(command):
            showTerminalHandoff(command)
        case let .sendPromptToPi(_, rawInput):
            sendComposer(steering: steering, prompt: rawInput)
        case .notASlashCommand:
            sendComposer(steering: steering)
        }
    }

    func selectSlashEntry(_ entry: SlashCommandEntry) {
        if let action = entry.nativeAction {
            runNativeSlash(action, arguments: nil)
        } else if let handoff = entry.handoffAction {
            showTerminalHandoff(handoff.rawValue)
        } else if requiresTerminal(entry.slashName) {
            showTerminalHandoff(entry.name)
        } else {
            explicitPiSlash = entry.slashName
            draftText = entry.slashName + " "
            focusComposer()
        }
    }

    private func requiresTerminal(_ slashName: String) -> Bool {
        let name = String(slashName.dropFirst()).lowercased()
        return TerminalHandoffAction(rawValue: name) != nil || SlashCommandPalette.excludedTUIOnlyCommands.contains(name)
            || NativeSlashAction(rawValue: name)?.terminalFallback == true
    }

    private func showTerminalHandoff(_ command: String) {
        terminalHandoff = "Run /\(command) in Pi in Terminal. Red Eye did not send it. End the Red Eye worker before opening the same saved conversation in Terminal."
    }

    private func sendComposer(steering: Bool, prompt: String? = nil) {
        guard canSendComposer, concurrentSubmission == nil, ensureWorkspace(), let directory = session.librarySummary.directory else { return }
        let conflicts = sessionRegistry.sameWorkingTreeConflicts(for: activeDraftHandle, workingDirectory: directory)
        if !session.isRunActive, !conflicts.isEmpty {
            concurrentSubmission = ConcurrentSubmission(handle: activeDraftHandle, directory: directory, draft: draftText,
                                                        attachments: session.attachments, steering: steering, prompt: prompt,
                                                        conflicts: conflicts)
            return
        }
        session.submitComposerDraft(steering: steering, text: prompt)
    }

    func confirmConcurrentSubmission(_ pending: ConcurrentSubmission) {
        concurrentSubmission = nil
        guard activeDraftHandle == pending.handle, session.librarySummary.directory == pending.directory,
              draftText == pending.draft, session.attachments == pending.attachments else { return }
        session.submitComposerDraft(steering: pending.steering, text: pending.prompt)
    }

    func showSessionInfo(atContext: Bool = false) {
        if effectiveLayout.sessionInfo == .collapsed { toggleSessionInfo() }
        if atContext { contextFocusRequest += 1 }
    }

    private func runNativeSlash(_ action: NativeSlashAction, arguments: String?) {
        let target = session
        let original = target.draftText
        switch action {
        case .new:
            newConversation()
        case .resume:
            searchConversations()
        case .session:
            showSessionInfo(atContext: true)
        case .model:
            composerPicker = .model
        case .thinking:
            composerPicker = .thinking
        case .fork:
            composerPicker = .fork
        case .name:
            if let arguments {
                Task { await runComposerAction(on: target) { try await target.renameSession(arguments) } }
            } else {
                composerRenamePresented = true
            }
        case .copy:
            Task { await copyLastReply() }
        case .compact:
            Task { await runComposerAction(on: target) { _ = try await target.compact(instructions: arguments) } }
        case .clone:
            Task { await runComposerAction(on: target) { try await target.cloneCurrentBranch() } }
        case .export:
            Task {
                await runComposerAction(on: target) {
                    let result = try await target.exportHTML()
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: result.path)])
                }
            }
        case .tree, .scopedModels, .settings, .changelog:
            showTerminalHandoff(action.rawValue)
            return
        case .hotkeys:
            composerError = "Return sends • Shift-Return inserts a newline • Command-N creates a conversation • Command-Shift-F opens library search."
        case .debug:
            composerError = "Worker: \(target.librarySummary.status.displayName). Context: \(target.contextUsage.accessibleLabel)."
        case .quit:
            RedEyeCommands.requestQuit(from: self)
            return
        }
        if target.draftText == original { target.draftText = "" }
    }

    func runComposerAction(on target: SessionCoordinator, action: () async throws -> Void) async {
        do { try await action() }
        catch {
            if !Task.isCancelled, activeDraftHandle == target.librarySummary.handle { composerError = error.localizedDescription }
        }
    }

    func chooseComposerFiles(insertPaths: Bool) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = insertPaths ? "Insert Path" : "Attach File"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = insertPaths
        panel.directoryURL = session.librarySummary.directory
        return panel.runModal() == .OK ? panel.urls : []
    }

    @discardableResult
    func attachComposerFiles(_ urls: [URL], to target: SessionCoordinator) async -> Bool {
        guard !urls.isEmpty else { return false }
        if target === session { composerError = nil }
        var succeeded = true
        for url in urls {
            do {
                let policy = target.imagePolicy
                let attachment = try await Task.detached(priority: .userInitiated) { try Self.readAttachment(url, policy: policy) }.value
                try Task.checkCancellation()
                if attachment.isImage {
                    try ComposerAttachmentValidator.validateForSubmission(attachments: [attachment], policy: target.imagePolicy)
                }
                try target.addAttachment(attachment)
            } catch {
                succeeded = false
                if !Task.isCancelled, target === session { composerError = error.localizedDescription }
            }
        }
        return succeeded
    }

    nonisolated private static func readAttachment(_ url: URL, policy: ComposerImagePolicy) throws -> ComposerAttachment {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) {
            guard let mime = type.preferredMIMEType else { throw ComposerAttachmentError.unsupportedImageType(filename: url.lastPathComponent) }
            let data = try ComposerAttachmentValidator.readFile(url, upTo: ComposerAttachmentLimits.default.maxImageBytes)
            return try ComposerAttachmentValidator.makeImage(filename: url.lastPathComponent, mimeType: mime, data: data, policy: policy)
        }
        return try ComposerAttachmentValidator.makeTextFile(url: url)
    }

    @discardableResult
    func pasteComposerImage(onlyIfImage: Bool = false) -> Bool {
        let board = NSPasteboard.general
        for type in [UTType.png, .jpeg, .gif, .webP, .tiff] {
            guard let data = board.data(forType: NSPasteboard.PasteboardType(type.identifier)), let mime = type.preferredMIMEType else { continue }
            do {
                composerError = nil
                let policy = session.imagePolicy
                let filename = "Pasted Image.\(type.preferredFilenameExtension ?? "img")"
                if type == .tiff {
                    try ComposerAttachmentValidator.validateImagePolicy(policy)
                    let image = try ClipboardImage.png(fromTIFF: data)
                    try session.attachImage(image, filename: "Pasted Image.png", mimeType: "image/png", policy: policy)
                } else {
                    try session.attachImage(data, filename: filename, mimeType: mime, policy: policy)
                }
            } catch { composerError = error.localizedDescription }
            return true
        }
        if !onlyIfImage { composerError = "There is no supported image on the clipboard." }
        return false
    }
}
