import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ComposerPicker: String, Identifiable {
    case model, thinking
    var id: String { rawValue }
}

enum ComposerDeliveryCopy {
    static func error(submission: SubmissionState, lastError: String?) -> String? {
        switch submission {
        case .unknownOutcome:
            return "Connection interrupted before delivery was confirmed. Your message is still in the box so you can review before sending again."
        case let .rejected(message):
            if message.localizedCaseInsensitiveContains("no model") || message.localizedCaseInsensitiveContains("api key") {
                return "Your message wasn’t sent. Set up a model and provider in Pi, then try again. Your draft is still in the box."
            }
            return "Your message wasn’t sent. Your draft is still in the box so you can review it and try again."
        default:
            return lastError
        }
    }
}

enum ComposerStarter: String, CaseIterable {
    case files = "@"
    case commands = "/"
    case shell = "!"

    var title: String {
        switch self {
        case .files: "Browse files"
        case .commands: "Commands"
        case .shell: "Run shell"
        }
    }

    func inserting(into draft: String, cursorOffset: Int?) -> (text: String, cursor: Int) {
        if self != .files {
            let token = draft.prefix { !$0.isWhitespace }
            if self == .commands, token.hasPrefix("/") { return (draft, token.utf16.count) }
            if self == .shell, token == "!" || token == "!!" { return (draft, token.utf16.count) }
            if token == "/" || token == "!" || token == "!!" {
                return ("\(rawValue)\(draft.dropFirst(token.count))", rawValue.utf16.count)
            }
            let text = draft.isEmpty ? rawValue : "\(rawValue) \(draft)"
            return (text, rawValue.utf16.count)
        }
        let offset = min(max(cursorOffset ?? draft.utf16.count, 0), draft.utf16.count)
        let index = Range(NSRange(location: offset, length: 0), in: draft)?.lowerBound ?? draft.endIndex
        let before = draft[..<index]
        let after = draft[index...]
        let prefix = before.last?.isWhitespace == false ? " " : ""
        let suffix = after.first?.isWhitespace == false ? " " : ""
        let insertion = "\(prefix)\(rawValue)"
        return ("\(before)\(insertion)\(suffix)\(after)", before.utf16.count + insertion.utf16.count)
    }
}

struct ComposerStarterRequest: Equatable {
    let id = UUID()
    let starter: ComposerStarter
    let draftHandle: SessionHandle?

    init(starter: ComposerStarter, draftHandle: SessionHandle? = nil) {
        self.starter = starter
        self.draftHandle = draftHandle
    }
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

    func routeComposerSubmission(steering: Bool, palette: SlashCommandPalette? = nil) {
        composerError = nil
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace).first
        if let chosen = explicitPiSlash, let token, token == chosen, !requiresTerminal(chosen) {
            sendComposer(steering: steering, prompt: trimmed)
            return
        }
        explicitPiSlash = nil
        guard trimmed.hasPrefix("/") else {
            sendComposer(steering: steering)
            return
        }
        switch (palette ?? SlashCommandPalette()).resolveSubmission(input: draftText) {
        case let .nativeAction(action, arguments):
            runNativeSlash(action, arguments: arguments, consumeDraft: true)
        case let .terminalHandoff(action, _):
            presentHandoff(action.operation)
        case .unsupportedTUIOnly:
            presentHandoff(.open)
        case let .sendPromptToPi(_, rawInput):
            sendComposer(steering: steering, prompt: rawInput)
        case .notASlashCommand:
            sendComposer(steering: steering)
        }
    }

    func selectSlashEntry(_ entry: SlashCommandEntry, replacingDraft: Bool = true, preservingSuffix suffix: String? = nil) {
        if let action = entry.nativeAction {
            if let suffix { draftText = suffix }
            runNativeSlash(action, arguments: nil, consumeDraft: replacingDraft && suffix == nil)
        } else if let handoff = entry.handoffAction {
            if let suffix { draftText = suffix }
            presentHandoff(handoff.operation)
        } else if requiresTerminal(entry.slashName) {
            if let suffix { draftText = suffix }
            presentHandoff(.open)
        } else {
            guard replacingDraft || draftText.isEmpty else {
                composerError = "Send or clear the current draft before inserting \(entry.slashName)."
                return
            }
            explicitPiSlash = entry.slashName
            draftText = "\(entry.slashName) \(suffix ?? "")"
            focusComposer()
        }
    }

    private func requiresTerminal(_ slashName: String) -> Bool {
        let name = String(slashName.dropFirst()).lowercased()
        return TerminalHandoffAction(rawValue: name) != nil || SlashCommandPalette.excludedTUIOnlyCommands.contains(name)
    }

    private func sendComposer(steering: Bool, prompt: String? = nil) {
        guard canSendComposer, concurrentSubmission == nil, ensureWorkspace(), let directory = session.librarySummary.directory else { return }
        if session.controls.sessionFile != nil, !workspaceExists {
            composerError = "The recorded workspace folder is missing. Choose a folder to continue before sending."
            return
        }
        let conflicts = sessionRegistry.sameWorkingTreeConflicts(for: activeDraftHandle, workingDirectory: directory)
        if !session.isRunActive, !conflicts.isEmpty {
            concurrentSubmission = ConcurrentSubmission(handle: activeDraftHandle, directory: directory, draft: draftText,
                                                        attachments: session.attachments, steering: steering, prompt: prompt,
                                                        conflicts: conflicts)
            return
        }
        launchComposer(steering: steering, prompt: prompt)
    }

    func confirmConcurrentSubmission(_ pending: ConcurrentSubmission) {
        concurrentSubmission = nil
        guard activeDraftHandle == pending.handle, session.librarySummary.directory == pending.directory,
              draftText == pending.draft, session.attachments == pending.attachments else { return }
        launchComposer(steering: pending.steering, prompt: pending.prompt)
    }

    private func launchComposer(steering: Bool, prompt: String?) {
        LaunchIntent.$temporary.withValue(temporaryDrafts.contains(activeDraftHandle)) {
            session.submitComposerDraft(steering: steering, text: prompt)
        }
    }

    func resolveRecoveredQueue(restore: Bool) {
        session.resolveRecoveredQueue(restore: restore)
        if restore { focusComposer() }
    }

    func showSessionInfo(atContext: Bool = false) {
        if effectiveLayout.sessionInfo == .collapsed { toggleSessionInfo() }
        if atContext { contextFocusRequest += 1 }
    }

    private func runNativeSlash(_ action: NativeSlashAction, arguments: String?, consumeDraft: Bool) {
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
            if canModifyBinding { presentation = .fork }
            else { composerError = "Start or resume an idle conversation before forking." }
        case .name:
            if let arguments {
                Task {
                    await runComposerAction(on: target) {
                        if target.controls.workerPhase == .dormant {
                            await target.ensureResumedForLiveAction()
                        }
                        try await target.renameSession(arguments)
                    }
                }
            } else {
                composerRenamePresented = true
            }
        case .copy:
            Task { await copyLastReply() }
        case .compact:
            if let arguments {
                runSessionAction { _ = try await $0.compact(instructions: arguments) }
            } else if canModifyBinding {
                presentation = .compact
            }
        case .clone:
            Task {
                await runComposerAction(on: target) {
                    if target.controls.workerPhase == .dormant
                        || target.controls.workerPhase == .starting
                        || target.controls.isReconcilingHistory {
                        await target.ensureResumedForLiveAction(waitForReconciliation: true)
                    }
                    try await target.cloneCurrentBranch()
                }
            }
        case .export:
            if canInspectPi { Task { await exportHTML() } }
        case .tree:
            browseTree()
        case .scopedModels:
            showSettings(.defaults)
        case .settings:
            showSettings(.general)
        case .changelog:
            Task { await showReleaseNotes() }
        case .hotkeys:
            shortcutsRequest += 1
        case .debug:
            presentation = .diagnostics
        case .quit:
            NSApplication.shared.terminate(nil)
            return
        }
        if consumeDraft, target.draftText == original { target.draftText = "" }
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
