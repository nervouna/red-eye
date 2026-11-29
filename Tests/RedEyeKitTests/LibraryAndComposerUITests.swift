import Foundation
import Testing
@testable import RedEyeKit

@MainActor
struct LibraryAndComposerUITests {
    @Test func historyStartsOnlyAfterPresentationAndRemergesWithoutDuplicates() async throws {
        try await withLibrary { window, _, worker, saved in
            let initial = window.activeDraftHandle
            window.draftText = "Unsent"
            await window.discoverLibrary()
            #expect(!window.libraryDiscoveryComplete)
            #expect(!window.libraryRows.contains { $0.sessionFile == saved })
            window.composerDidPresent()
            window.toggleConversations()
            await window.discoverLibrary()
            #expect(!window.libraryDiscoveryComplete)
            window.toggleConversations()
            await window.discoverLibrary()
            #expect(window.libraryDiscoveryComplete)
            let row = try #require(window.libraryRows.first { $0.sessionFile?.path == saved.path })
            window.togglePin(row)
            #expect(window.preferences.pinnedReferences == [saved.path])
            #expect(await worker.commands.isEmpty)
            for mode in ConversationGroupingMode.allCases {
                window.setGroupingMode(mode)
                #expect(window.librarySections.first?.rows.map(\.title) == ["Saved fixture"])
                #expect(window.librarySections.dropFirst().flatMap(\.rows).map(\.status) == [.draft])
            }
            window.refreshLibrary()
            await window.discoverLibrary()
            #expect(window.libraryRows.count == 2)
            #expect(window.activeDraftHandle == initial)
            #expect(window.draftText == "Unsent")
            await window.activateLibraryRow(row)
            #expect(window.libraryRows.filter { $0.sessionFile == saved }.map(\.status) == [.ready])
            window.toggleConversations()
            window.toggleConversations()
            #expect(window.librarySections.first?.rows.first?.id == row.id)
            #expect(window.session.librarySummary.file == saved)
            window.selectDraft(initial)
            #expect(window.draftText == "Unsent")
        }
    }

    @Test func nativeAndTerminalSlashCommandsDoNotReachPiButExtensionDoes() async throws {
        try await withLibrary { window, _, worker, saved in
            window.draftText = "/session"
            window.submitDraft()
            #expect(window.contextFocusRequest == 1)
            #expect(window.effectiveLayout.sessionInfo != .collapsed)
            window.draftText = "/login"
            window.submitDraft()
            #expect(window.terminalHandoff?.contains("/login") == true)
            #expect(window.draftText == "/login")
            #expect(await worker.commands.isEmpty)
            let session = window.openSavedSession(sessionFile: saved, workingDirectory: saved.deletingLastPathComponent())
            try await eventually { session.controls.workerPhase == .ready && session.canSubmit }
            let commands = try await session.loadSlashCommands()
            window.draftText = "/fixture argument"
            window.routeComposerSubmission(steering: false, palette: .init(discoveredCommands: commands))
            try await eventually { session.draftText.isEmpty }
            #expect(await worker.commands.filter { $0.wireType == "prompt" } == [.prompt(message: "/fixture argument")])
        }
    }

    @Test func attachmentPolicyRejectsDeliveryWithoutDiscardingDraft() async throws {
        try await withLibrary { window, _, worker, saved in
            let session = window.openSavedSession(sessionFile: saved, workingDirectory: saved.deletingLastPathComponent())
            try await eventually { session.controls.workerPhase == .ready && session.canSubmit }
            window.draftText = "Keep this"
            let settings = saved.deletingLastPathComponent().appending(path: ".pi")
            try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
            let file = settings.appending(path: "settings.json")
            try Data(#"{"images":{"blockImages":false}}"#.utf8).write(to: file)
            let image = Data([1])
            #expect(throws: ComposerAttachmentError.modelDoesNotSupportImages) {
                try session.attachImage(image, filename: "small.png", mimeType: "image/png", policy: session.imagePolicy)
            }
            try Data(#"{"images":{"blockImages":true}}"#.utf8).write(to: file)
            #expect(throws: ComposerAttachmentError.imagesBlockedBySettings) {
                try session.attachImage(image, filename: "small.png", mimeType: "image/png", policy: session.imagePolicy)
            }
            let large = saved.deletingLastPathComponent().appending(path: "large.txt")
            try Data(count: ComposerAttachmentLimits.default.maxTextFileBytes + 1).write(to: large)
            #expect(await !window.attachComposerFiles([large], to: session))
            #expect(window.composerError?.contains("text attachment limit") == true)
            #expect(window.draftText == "Keep this")
            #expect(session.attachments.isEmpty)
            #expect(await worker.commands.allSatisfy { $0.wireType != "prompt" })
        }
    }

    @Test(arguments: [
        (#"{"path":"auth/retry.swift","offset":4}"#, "auth/retry.swift"),
        (#"{"command":"swift test"}"#, "swift test"),
        (#"{"custom":42}"#, #"{"custom":42}"#),
        ("raw target", "raw target"),
        ("{}", "")
    ])
    func toolLogShowsATargetWithoutLosingUnknownArguments(arguments: String, expected: String) {
        #expect(ToolLogTarget.label(arguments: nil, fallback: arguments) == expected)
    }

    @Test func sharedContextStartsUnknownAndUsesLiveStats() async throws {
        try await withLibrary { window, _, _, saved in
            #expect(window.session.contextUsage.ringDisplayText == "-")
            #expect(window.session.contextUsage.accessibleLabel == "Context not available")
            let session = window.openSavedSession(sessionFile: saved, workingDirectory: saved.deletingLastPathComponent())
            try await eventually { session.controls.workerPhase == .ready }
            try await session.updateContextUsage()
            #expect(window.session.contextUsage.ringDisplayText == "25%")
            #expect(window.session.contextUsage.accessibleLabel.contains("25 of 100 tokens"))
        }
    }

    @Test func backgroundDialogBadgesAndJumpsWithoutStartingAnotherWorker() async throws {
        try await withLibrary { window, _, worker, saved in
            let session = window.openSavedSession(sessionFile: saved, workingDirectory: saved.deletingLastPathComponent())
            try await eventually { session.controls.workerPhase == .ready }
            session.keepLive = true
            window.newConversation()
            window.draftText = "Other draft"
            let other = window.activeDraftHandle
            await worker.publish(.inbound(.extensionUIRequest(.confirm(id: "waiting", title: "Continue?", message: "", timeout: nil))))
            try await eventually { window.backgroundNeedsInput.count == 1 }
            #expect(window.activeDraftHandle == other)
            window.jumpToNeedsInput()
            #expect(window.activeDraftHandle == session.state.handle)
            #expect(window.backgroundNeedsInput.count == 0)
            #expect(await worker.commands.filter { $0 == .getState }.count == 1)
            window.selectDraft(other)
            #expect(window.draftText == "Other draft")
        }
    }

    @Test func sameCanonicalWorkspaceRequiresConfirmationBeforeSecondSend() async throws {
        try await withLibrary { window, _, worker, saved in
            let workspace = saved.deletingLastPathComponent()
            let first = window.openSavedSession(sessionFile: saved, workingDirectory: workspace)
            try await eventually { first.controls.workerPhase == .ready && first.canSubmit }
            await worker.emit(.agentStart)
            try await eventually { first.isRunActive }
            window.newConversation()
            let alias = workspace.appending(path: "alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: workspace)
            window.selectedWorkspacePath = alias.path
            window.draftText = "Second run"
            window.submitDraft()
            let warning = try #require(window.concurrentSubmission)
            #expect(warning.conflicts.map(\.session) == [first.librarySummary.handle])
            #expect(window.session.controls.workerPhase == .dormant)
            #expect(window.draftText == "Second run")
            #expect(await worker.commands.allSatisfy { $0.wireType != "prompt" })
            window.draftText = "A different draft"
            window.confirmConcurrentSubmission(warning)
            #expect(window.concurrentSubmission == nil)
            #expect(window.session.controls.workerPhase == .dormant)
            #expect(window.draftText == "A different draft")
        }
    }

    @Test func extensionPrefillWaitsForDirtyDraftDecision() async throws {
        try await withLibrary { window, _, worker, saved in
            let session = window.openSavedSession(sessionFile: saved, workingDirectory: saved.deletingLastPathComponent())
            try await eventually { session.controls.workerPhase == .ready }
            window.draftText = "My draft"
            await worker.publish(.inbound(.extensionUIRequest(.setEditorText(id: "prefill", text: "Suggested text"))))
            try await eventually { session.controls.pendingPrefill == "Suggested text" }
            #expect(window.draftText == "My draft")
            session.acceptPrefill(true)
            #expect(window.draftText == "My draft\nSuggested text")
            #expect(session.controls.pendingPrefill == nil)
            await worker.publish(.inbound(.extensionUIRequest(.setEditorText(id: "replace", text: "Replacement"))))
            try await eventually { session.controls.pendingPrefill == "Replacement" }
            session.replaceWithPrefill()
            #expect(window.draftText == "Replacement")
        }
    }

    @Test(arguments: [
        (-60.0, "now"), (0, "now"), (59, "now"), (60, "1m"), (3599, "59m"),
        (3600, "1h"), (86399, "23h"), (86400, "1d"), (604799, "6d"),
        (604800, "1w"), (1209600, "2w")
    ])
    func compactRelativeTimestampBoundaries(age: TimeInterval, expected: String) {
        let now = Date(timeIntervalSince1970: 1_776_268_800)
        #expect(CompactRelativeTimeFormatter.format(now.addingTimeInterval(-age), now: now) == expected)
    }

    @Test func compactRelativeTimestampUsesShortDateForOlderItemsAndOmitsUnknownDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_US")
        let now = Date(timeIntervalSince1970: 1_776_268_800)
        let oldDate = calendar.date(from: DateComponents(year: 2026, month: 1, day: 3))!

        #expect(CompactRelativeTimeFormatter.format(.distantPast, now: now) == "")
        #expect(CompactRelativeTimeFormatter.format(oldDate, now: now, calendar: calendar, locale: locale) == "Jan 3")
    }

    @Test func workspaceSubtitlesDisambiguateVisibleTitlesOutsideDirectorySections() {
        let client = URL(fileURLWithPath: "/projects/client/web")
        let server = URL(fileURLWithPath: "/projects/server/web")
        func row(_ title: String, in workspace: URL) -> LibraryConversationRow {
            LibraryConversationRow(
                identity: .draft(SessionHandle()), workingDirectory: workspace, title: title,
                status: .draft, lastUpdated: .distantPast
            )
        }
        let pinned = row("Fix retries", in: client)
        let duplicate = row("Fix retries", in: server)
        let sameWorkspace = row("Fix retries", in: server)
        let unique = row("Write tests", in: client)
        let sections = [
            LibrarySection(id: "pinned", title: "Pinned", rows: [pinned], isPinnedSection: true),
            LibrarySection(id: "ordinary", title: "Ordinary", rows: [duplicate, sameWorkspace, unique])
        ]

        let day = SidebarWorkspaceDisambiguation.subtitles(in: sections, grouping: .day, collapsedSectionIDs: [])
        #expect(day == [pinned.id: "client/web", duplicate.id: "server/web", sameWorkspace.id: "server/web"])
        let directory = SidebarWorkspaceDisambiguation.subtitles(in: sections, grouping: .workingDirectory, collapsedSectionIDs: [])
        #expect(directory == [pinned.id: "client/web"])
        let collapsed = SidebarWorkspaceDisambiguation.subtitles(in: sections, grouping: .status, collapsedSectionIDs: ["pinned"])
        #expect(collapsed.isEmpty)
    }

    @Test func displayedRowIdentityTracksActiveConversationAndSurvivesFailedOpen() async throws {
        try await withLibrary { window, _, _, saved in
            window.composerDidPresent()
            await window.discoverLibrary()

            let firstHandle = window.activeDraftHandle
            window.draftText = "First draft"
            #expect(window.displayedRowIdentity(in: window.libraryRows) == .draft(firstHandle))

            window.newConversation()
            let secondHandle = window.activeDraftHandle
            #expect(secondHandle != firstHandle)
            #expect(window.displayedRowIdentity(in: window.libraryRows) == .draft(secondHandle))

            let missingFile = saved.deletingLastPathComponent().appending(path: "missing-workspace.jsonl")
            let missingWorkspace = saved.deletingLastPathComponent().appending(path: "does-not-exist", directoryHint: .isDirectory)
            let missingHeader = try JSONEncoder().encode(["type": "session", "id": "missing", "cwd": missingWorkspace.path])
            try (missingHeader + Data("\n".utf8)).write(to: missingFile)
            let failedRow = LibraryConversationRow(
                identity: .saved(profileRoot: missingFile.deletingLastPathComponent().path, canonicalFilePath: missingFile.path),
                sessionFile: missingFile,
                workingDirectory: missingWorkspace,
                title: "Missing Workspace",
                status: .saved,
                lastUpdated: Date()
            )

            await window.activateLibraryRow(failedRow)
            #expect(!window.isSelected(failedRow))
            #expect(window.displayedRowIdentity(in: window.libraryRows) == .draft(secondHandle))

            window.selectDraft(firstHandle)
            #expect(window.displayedRowIdentity(in: window.libraryRows) == .draft(firstHandle))
        }
    }

    @Test func showMissingWorkspacesTogglesVisibilityAndTruncatesLongErrorTitles() async throws {
        try await withLibrary { window, _, _, saved in
            let root = saved.deletingLastPathComponent()
            let missingFile = root.appending(path: "missing-workspace.jsonl")
            let missingWorkspace = root.appending(path: "absent-worktree", directoryHint: .isDirectory)
            let longPrompt = String(repeating: "a", count: 160)
            let missingHeader = try JSONEncoder().encode(["type": "session", "id": "missing", "cwd": missingWorkspace.path])
            let missingPrompt = try JSONSerialization.data(withJSONObject: [
                "type": "message",
                "message": ["role": "user", "content": longPrompt]
            ])
            try (missingHeader + Data("\n".utf8) + missingPrompt + Data("\n".utf8)).write(to: missingFile)

            window.composerDidPresent()
            await window.discoverLibrary()
            #expect(window.libraryDiscoveryComplete)

            let defaultFiles = window.librarySections.flatMap(\.rows).compactMap { $0.sessionFile?.lastPathComponent }
            #expect(defaultFiles == ["fixture.jsonl"])

            window.libraryShowMissingWorkspaces = true
            let revealedRows = window.librarySections.flatMap(\.rows)
            let revealedFiles = revealedRows.compactMap { $0.sessionFile?.lastPathComponent }
            #expect(revealedFiles.contains("fixture.jsonl"))
            #expect(revealedFiles.contains("missing-workspace.jsonl"))

            let missingRow = try #require(revealedRows.first { $0.sessionFile?.lastPathComponent == "missing-workspace.jsonl" })
            await window.activateLibraryRow(missingRow)
            let error = try #require(window.libraryError)
            #expect(error.contains(missingWorkspace.path))
            #expect(!error.contains(longPrompt))

            window.libraryShowMissingWorkspaces = false
            let rehiddenFiles = window.librarySections.flatMap(\.rows).compactMap { $0.sessionFile?.lastPathComponent }
            #expect(rehiddenFiles == ["fixture.jsonl"])
        }
    }

    @Test func transcriptTimelineDisplayModeDistinguishesLoadingEmptyAndTimeline() {
        let emptyState = SessionTranscript(SessionState())
        #expect(TranscriptTimelineView.displayMode(for: emptyState, isReconcilingHistory: true) == .loading)
        #expect(TranscriptTimelineView.displayMode(for: emptyState, isReconcilingHistory: false) == .empty)

        var truncatedSessionState = SessionState()
        truncatedSessionState.historyTruncated = true
        let truncatedState = SessionTranscript(truncatedSessionState)
        #expect(TranscriptTimelineView.displayMode(for: truncatedState, isReconcilingHistory: true) == .timeline)
        #expect(TranscriptTimelineView.displayMode(for: truncatedState, isReconcilingHistory: false) == .timeline)

        var populatedSessionState = SessionState()
        populatedSessionState.authoritativeRows = [
            TimelineRow(id: .entry("e1"), content: .user(blocks: [.text(id: "t1", text: "Hello")]))
        ]
        let populatedState = SessionTranscript(populatedSessionState)
        #expect(TranscriptTimelineView.displayMode(for: populatedState, isReconcilingHistory: true) == .timeline)
        #expect(TranscriptTimelineView.displayMode(for: populatedState, isReconcilingHistory: false) == .timeline)
    }

    private func withLibrary(
        _ run: (WindowState, SessionRegistry, ScriptedSessionWorker, URL) async throws -> Void
    ) async throws {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let root = temp.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let saved = root.appending(path: "fixture.jsonl")
        let header = try JSONEncoder().encode(["type": "session", "id": "fixture", "cwd": root.path])
        try (header + Data("\n{\"type\":\"session_info\",\"name\":\"Saved fixture\"}\n".utf8)).write(to: saved)
        let worker = ScriptedSessionWorker(generation: 1, file: saved)
        let registry = SessionRegistry(workerFactory: { _, _ in worker })
        let window = WindowState(preferences: .init(showSessionInfo: false), preferencesStore: nil,
                                 sessionRegistry: registry, libraryEnvironment: ["PI_CODING_AGENT_SESSION_DIR": root.path])
        do {
            try await run(window, registry, worker, saved)
        } catch {
            await registry.shutdownAllWorkers()
            throw error
        }
        await registry.shutdownAllWorkers()
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}
