import AppKit
import Foundation
import Observation
import os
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
            #expect(await worker.commands.isEmpty)
            #expect(window.libraryRows.filter { $0.sessionFile == saved }.map(\.status) == [.saved])
            #expect(window.session.librarySummary.file == saved)
            #expect(!window.shouldShowWorkspaceBanner)
            window.toggleConversations()
            window.toggleConversations()
            #expect(window.librarySections.first?.rows.first?.id == row.id)
            window.draftText = "Resume via send"
            window.submitDraft()
            try await eventually { window.session.controls.workerPhase == .ready && window.draftText.isEmpty }
            #expect(window.libraryRows.filter { $0.sessionFile == saved }.map(\.status) == [.ready])
            window.selectDraft(initial)
            #expect(window.draftText == "Unsent")
        }
    }

    @Test(arguments: [true, false])
    func recentReferenceHasNoCalendarDateAndMergesWithExplicitPreviewBeforeDiscovery(openUsingAlias: Bool) async throws {
        try await withLibrary { window, _, worker, saved in
            let directory = saved.deletingLastPathComponent()
            let alias = directory.appending(path: "alias.jsonl")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: saved)
            let modifiedAt = Date(timeIntervalSince1970: 1_732_000_000)
            try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: saved.path)
            window.preferences.recentReferences = [alias.path]

            let section = try #require(window.librarySections.first { $0.rows.contains { $0.sessionFile == alias } })
            #expect(section.title == "Date Unknown")
            let reference = try #require(section.rows.first)
            let canonicalRow = LibraryConversationRow(
                identity: .saved(profileRoot: directory.path, canonicalFilePath: saved.path),
                sessionFile: saved, title: saved.lastPathComponent, status: .saved, lastUpdated: .distantPast
            )
            await window.activateLibraryRow(openUsingAlias ? reference : canonicalRow)

            let savedRows = window.libraryRows.filter { $0.sessionFile != nil }
            #expect(savedRows.map(\.sessionFile) == [saved])
            #expect(savedRows.map(\.sessionId) == ["fixture"])
            #expect(savedRows.map(\.lastUpdated) == [modifiedAt])
            #expect(window.displayedRowIdentity(in: savedRows) == savedRows.first?.id)
            #expect(!window.libraryDiscoveryComplete)
            #expect(await worker.commands.isEmpty)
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
        #expect(day == [pinned.id: "client/web", duplicate.id: "server/web", sameWorkspace.id: "server/web", unique.id: "client/web"])
        let directory = SidebarWorkspaceDisambiguation.subtitles(in: sections, grouping: .workingDirectory, collapsedSectionIDs: [])
        #expect(directory == [pinned.id: "client/web"])
        let collapsed = SidebarWorkspaceDisambiguation.subtitles(in: sections, grouping: .status, collapsedSectionIDs: ["pinned"])
        #expect(collapsed == [duplicate.id: "server/web", sameWorkspace.id: "server/web", unique.id: "client/web"])
    }

    @Test func displayedRowIdentityTracksActiveConversationAndSurvivesMissingFile() async throws {
        try await withLibrary { window, _, worker, saved in
            window.composerDidPresent()
            await window.discoverLibrary()

            let firstHandle = window.activeDraftHandle
            window.draftText = "First draft"
            #expect(window.displayedRowIdentity(in: window.libraryRows) == .draft(firstHandle))

            window.newConversation()
            let secondHandle = window.activeDraftHandle
            #expect(secondHandle != firstHandle)
            #expect(window.displayedRowIdentity(in: window.libraryRows) == .draft(secondHandle))

            let missingPin = LibraryConversationRow(
                identity: .saved(profileRoot: saved.deletingLastPathComponent().path, canonicalFilePath: "/tmp/nonexistent-pin.jsonl"),
                sessionFile: URL(fileURLWithPath: "/tmp/nonexistent-pin.jsonl"),
                title: "Missing Pin",
                isMissingFile: true,
                isPinned: true,
                status: .saved,
                lastUpdated: Date()
            )
            await window.activateLibraryRow(missingPin)
            #expect(!window.isSelected(missingPin))
            #expect(window.displayedRowIdentity(in: window.libraryRows) == .draft(secondHandle))

            let missingWorkspaceFile = saved.deletingLastPathComponent().appending(path: "missing-workspace.jsonl")
            let missingWorkspace = saved.deletingLastPathComponent().appending(path: "does-not-exist", directoryHint: .isDirectory)
            let missingHeader = try JSONEncoder().encode(["type": "session", "id": "missing", "cwd": missingWorkspace.path])
            let missingPrompt = try JSONSerialization.data(withJSONObject: [
                "type": "message",
                "id": "m1",
                "message": ["role": "user", "content": "Read-only history message"]
            ])
            try (missingHeader + Data("\n".utf8) + missingPrompt + Data("\n".utf8)).write(to: missingWorkspaceFile)
            let missingWorkspaceRow = LibraryConversationRow(
                identity: .saved(profileRoot: missingWorkspaceFile.deletingLastPathComponent().path, canonicalFilePath: missingWorkspaceFile.path),
                sessionFile: missingWorkspaceFile,
                workingDirectory: missingWorkspace,
                title: "Missing Workspace",
                status: .saved,
                lastUpdated: Date()
            )

            await window.activateLibraryRow(missingWorkspaceRow)
            #expect(window.isSelected(missingWorkspaceRow))
            #expect(window.libraryError == nil)
            #expect(window.hasMissingWorkspace)
            #expect(window.shouldShowWorkspaceBanner)
            #expect(window.session.transcript.rows.map(\.id) == [.entry("m1")])
            #expect(await worker.commands.isEmpty)

            window.draftText = "Do not spawn in missing folder"
            window.submitDraft()
            #expect(window.composerError != nil)
            #expect(window.draftText == "Do not spawn in missing folder")
            #expect(await worker.commands.isEmpty)

            window.selectDraft(firstHandle)
            #expect(window.displayedRowIdentity(in: window.libraryRows) == .draft(firstHandle))
        }
    }

    @Test func showMissingWorkspacesTogglesVisibilityAndPreviewsWithoutBlockingError() async throws {
        try await withLibrary { window, _, worker, saved in
            let root = saved.deletingLastPathComponent()
            let missingFile = root.appending(path: "missing-workspace.jsonl")
            let missingWorkspace = root.appending(path: "absent-worktree", directoryHint: .isDirectory)
            let longPrompt = String(repeating: "a", count: 160)
            let missingHeader = try JSONEncoder().encode(["type": "session", "id": "missing", "cwd": missingWorkspace.path])
            let missingPrompt = try JSONSerialization.data(withJSONObject: [
                "type": "message",
                "id": "mw-1",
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
            #expect(window.libraryError == nil)
            #expect(window.isSelected(missingRow))
            #expect(window.session.transcript.rows.map(\.id) == [.entry("mw-1")])
            #expect(await worker.commands.isEmpty)

            window.libraryShowMissingWorkspaces = false
            let rehiddenFiles = window.librarySections.flatMap(\.rows).compactMap { $0.sessionFile?.lastPathComponent }
            #expect(rehiddenFiles == ["fixture.jsonl"])
        }
    }

    @Test func quietSidebarRowsAndEmptyLibraryStateOmitWorkerNoise() {
        let now = Date(timeIntervalSince1970: 1_776_268_800)
        func row(status: LibraryConversationStatus, missingFile: Bool = false) -> LibraryConversationRow {
            LibraryConversationRow(
                identity: .draft(SessionHandle()),
                title: "Conversation",
                isMissingFile: missingFile,
                status: status,
                lastUpdated: now
            )
        }

        #expect(ConversationsSidebarView.statusBadge(for: row(status: .saved)) == nil)
        #expect(ConversationsSidebarView.statusBadge(for: row(status: .ready)) == nil)
        #expect(ConversationsSidebarView.statusBadge(for: row(status: .draft)) == nil)
        #expect(ConversationsSidebarView.statusBadge(for: row(status: .working)) == .working)
        #expect(ConversationsSidebarView.statusBadge(for: row(status: .needsInput)) == .needsInput)
        #expect(ConversationsSidebarView.statusBadge(for: row(status: .interrupted)) == .interrupted)
        #expect(ConversationsSidebarView.statusBadge(for: row(status: .saved, missingFile: true)) == .missingFile)

        let untouchedDraft = row(status: .draft)
        let untouchedSection = LibrarySection(id: "day:today", title: "Today", rows: [untouchedDraft])
        let emptyPresentation = ConversationsSidebarView.sidebarPresentation(
            sections: [untouchedSection],
            untouchedDraftIdentities: [untouchedDraft.id],
            isUnfiltered: true,
            discoveryComplete: true,
            contentSearchPending: false
        )
        #expect(emptyPresentation.sections.isEmpty)
        #expect(emptyPresentation.emptyState == .noConversationsYet)

        let dirtyPresentation = ConversationsSidebarView.sidebarPresentation(
            sections: [untouchedSection],
            untouchedDraftIdentities: [],
            isUnfiltered: true,
            discoveryComplete: true,
            contentSearchPending: false
        )
        #expect(dirtyPresentation.sections.count == 1)
        #expect(dirtyPresentation.emptyState == nil)

        let filteredEmptyPresentation = ConversationsSidebarView.sidebarPresentation(
            sections: [],
            untouchedDraftIdentities: [untouchedDraft.id],
            isUnfiltered: false,
            discoveryComplete: true,
            contentSearchPending: false
        )
        #expect(filteredEmptyPresentation.sections.isEmpty)
        #expect(filteredEmptyPresentation.emptyState == .noMatches)
    }

    @Test func switchingAwayMidPreviewCancelsPreviousLoadAndShowsNewConversation() async throws {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let root = temp.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appending(path: "a.jsonl")
        let fileB = root.appending(path: "b.jsonl")
        for (file, id, text) in [(fileA, "ea", "Alpha prompt"), (fileB, "eb", "Beta prompt")] {
            let header = try JSONEncoder().encode(["type": "session", "id": id, "cwd": root.path])
            let msg = try JSONSerialization.data(withJSONObject: [
                "type": "message",
                "id": id,
                "message": ["role": "user", "content": text]
            ])
            try (header + Data("\n".utf8) + msg + Data("\n".utf8)).write(to: file)
        }

        let worker = ScriptedSessionWorker(generation: 1, file: fileA)
        let registry = SessionRegistry(workerFactory: { _, _ in worker })
        let window = WindowState(preferences: .init(showSessionInfo: false), preferencesStore: nil,
                                 sessionRegistry: registry, libraryEnvironment: ["PI_CODING_AGENT_SESSION_DIR": root.path])
        window.composerDidPresent()
        await window.discoverLibrary()

        let rowA = try #require(window.libraryRows.first { $0.sessionFile?.lastPathComponent == "a.jsonl" })
        let rowB = try #require(window.libraryRows.first { $0.sessionFile?.lastPathComponent == "b.jsonl" })

        actor SlowGate {
            private var started = false
            private var onStart: CheckedContinuation<Void, Never>?
            private var onRelease: CheckedContinuation<Void, Never>?

            func pause() async {
                started = true
                onStart?.resume()
                onStart = nil
                await withCheckedContinuation { onRelease = $0 }
            }

            func waitStarted() async {
                if started { return }
                await withCheckedContinuation { onStart = $0 }
            }

            func release() {
                onRelease?.resume()
                onRelease = nil
            }
        }

        let gate = SlowGate()
        let coordA = registry.coordinator(for: SessionHandle(), workingDirectory: root)
        coordA.localHistoryReader = { url in
            await gate.pause()
            return try await LocalSessionHistoryReader.read(from: url)
        }
        window.selectDraft(coordA.librarySummary.handle)
        coordA.previewSavedSession(sessionFile: fileA, workingDirectory: root)
        await gate.waitStarted()

        await window.activateLibraryRow(rowB)
        await gate.release()
        try await Task.sleep(for: .milliseconds(30))

        #expect(window.isSelected(rowB))
        #expect(window.session.transcript.rows.map(\.id) == [.entry("eb")])
        #expect(coordA.state.authoritativeRows.isEmpty)
        #expect(!coordA.controls.isReconcilingHistory)
        #expect(await worker.commands.isEmpty)
        #expect(rowA.sessionFile != nil)

        await registry.shutdownAllWorkers()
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

    @Test func cloneSlashCommandOnDormantPreviewWaitsForPostResumeReconciliation() async throws {
        try await withLibrary { window, _, worker, saved in
            let header = try JSONEncoder().encode(["type": "session", "id": "fixture", "cwd": saved.deletingLastPathComponent().path])
            let message = try JSONSerialization.data(withJSONObject: [
                "type": "message",
                "id": "seed",
                "message": ["role": "user", "content": "Saved turn"]
            ])
            try (header + Data("\n".utf8) + message + Data("\n".utf8)).write(to: saved)

            await worker.holdGetEntries()
            window.composerDidPresent()
            await window.discoverLibrary()
            let row = try #require(window.libraryRows.first { $0.sessionFile?.path == saved.path })
            await window.activateLibraryRow(row)
            #expect(window.session.controls.workerPhase == .dormant)
            #expect(await worker.commands.isEmpty)

            window.draftText = "/clone"
            window.submitDraft()

            await worker.waitForGetEntries()
            #expect(window.session.controls.isReconcilingHistory)
            #expect(!(await worker.commands.contains(.clone)))
            #expect(window.composerError == nil)

            await worker.releaseGetEntries()
            try await eventually {
                window.session.controls.sessionFile?.lastPathComponent == "clone.jsonl"
                    && !window.session.controls.isReconcilingHistory
            }
            #expect(window.composerError == nil)
            #expect(await worker.commands.contains(.clone))
        }
    }

    @Test func reselectingAndRefreshingDormantPreviewReflectsExternalSessionUpdates() async throws {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        let root = temp.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appending(path: "a.jsonl")
        let fileB = root.appending(path: "b.jsonl")

        func encodeLine(_ object: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: object) + Data("\n".utf8)
        }

        var dataA = Data()
        dataA.append(try encodeLine(["type": "session", "id": "sess-a", "cwd": root.path]))
        dataA.append(try encodeLine(["type": "session_info", "id": "info-1", "name": "Initial Title"]))
        dataA.append(try encodeLine(["type": "message", "id": "a1", "parentId": "info-1", "message": ["role": "user", "content": "First"]]))
        try dataA.write(to: fileA)

        var dataB = Data()
        dataB.append(try encodeLine(["type": "session", "id": "sess-b", "cwd": root.path]))
        dataB.append(try encodeLine(["type": "message", "id": "b1", "parentId": NSNull(), "message": ["role": "user", "content": "Other"]]))
        try dataB.write(to: fileB)

        let worker = ScriptedSessionWorker(generation: 1, file: fileA)
        let registry = SessionRegistry(workerFactory: { _, _ in worker })
        let window = WindowState(preferences: .init(showSessionInfo: false), preferencesStore: nil,
                                 sessionRegistry: registry, libraryEnvironment: ["PI_CODING_AGENT_SESSION_DIR": root.path])

        window.composerDidPresent()
        await window.discoverLibrary()
        let rowA = try #require(window.libraryRows.first { $0.sessionFile?.path == fileA.path })
        let rowB = try #require(window.libraryRows.first { $0.sessionFile?.path == fileB.path })

        await window.activateLibraryRow(rowA)
        #expect(window.session.controls.sessionName == "Initial Title")
        #expect(window.session.transcript.rows.map(\.id) == [.entry("a1")])
        #expect(await worker.commands.isEmpty)

        await window.activateLibraryRow(rowB)
        #expect(window.session.transcript.rows.map(\.id) == [.entry("b1")])

        dataA.append(try encodeLine(["type": "session_info", "id": "info-2", "parentId": "a1", "name": "Updated Title"]))
        dataA.append(try encodeLine(["type": "message", "id": "a2", "parentId": "info-2", "message": ["role": "assistant", "content": [["type": "text", "text": "Second"]]]]))
        try dataA.write(to: fileA)

        await window.activateLibraryRow(rowA)
        #expect(window.session.controls.sessionName == "Updated Title")
        #expect(window.selectedConversationTitle == "Updated Title")
        #expect(window.session.transcript.rows.map(\.id) == [.entry("a1"), .entry("a2")])
        #expect(await worker.commands.isEmpty)

        dataA.append(try encodeLine(["type": "session_info", "id": "info-3", "parentId": "a2", "name": "Refreshed Title"]))
        dataA.append(try encodeLine(["type": "message", "id": "a3", "parentId": "info-3", "message": ["role": "user", "content": "Third"]]))
        try dataA.write(to: fileA)

        window.refreshLibrary()
        await window.session.waitForPreviewLoad()
        #expect(window.session.controls.sessionName == "Refreshed Title")
        #expect(window.selectedConversationTitle == "Refreshed Title")
        #expect(window.session.transcript.rows.map(\.id) == [.entry("a1"), .entry("a2"), .entry("a3")])
        #expect(await worker.commands.isEmpty)

        await registry.shutdownAllWorkers()
    }

    @Test func nativeSidebarFilterMenuBuildsCheckmarksEnablementAndDispatchesActionsWithoutPi() async throws {
        _ = NSApplication.shared
        try await withLibrary { window, _, worker, _ in
            var startSearchCalls = 0
            var cancelSearchCalls = 0

            @MainActor
            func buildMenu(activeSearch: Bool = false, hasResults: Bool = false) -> NSMenu {
                ConversationsSidebarView.makeFilterMenu(
                    windowState: window,
                    hasActiveContentSearch: activeSearch,
                    hasContentResults: hasResults,
                    startContentSearch: { startSearchCalls += 1 },
                    cancelContentSearch: { cancelSearchCalls += 1 }
                )
            }

            @MainActor
            func dispatch(_ item: NSMenuItem) throws {
                let action = try #require(item.action)
                #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
            }

            let initialMenu = buildMenu()
            initialMenu.update()
            #expect(initialMenu.items.map { $0.isSeparatorItem ? "-" : $0.title } == [
                "Group by",
                "-",
                "Named Only",
                "Current Directory",
                "Show Missing Workspaces",
                "Sort Order",
                "-",
                "Search File Contents",
                "-",
                "Open Pi Conversation…",
                "Add History Folder…",
                "Refresh History"
            ])

            let groupSubmenu = try #require(initialMenu.item(withTitle: "Group by")?.submenu)
            groupSubmenu.update()
            #expect(groupSubmenu.items.map(\.title) == ["Day", "Working Directory", "Status"])
            #expect(groupSubmenu.item(withTitle: "Day")?.state == .on)
            #expect(groupSubmenu.item(withTitle: "Working Directory")?.state == .off)
            #expect(groupSubmenu.item(withTitle: "Status")?.state == .off)

            let statusModeItem = try #require(groupSubmenu.item(withTitle: "Status"))
            #expect(statusModeItem.isEnabled)
            try dispatch(statusModeItem)
            #expect(window.preferences.groupingMode == .status)

            let sortSubmenu = try #require(initialMenu.item(withTitle: "Sort Order")?.submenu)
            sortSubmenu.update()
            #expect(sortSubmenu.items.map(\.title) == ["Last Updated", "Thread", "Relevance"])
            #expect(sortSubmenu.item(withTitle: "Last Updated")?.state == .on)
            let threadItem = try #require(sortSubmenu.item(withTitle: "Thread"))
            #expect(threadItem.isEnabled)
            try dispatch(threadItem)
            #expect(window.librarySortOrder == .thread)

            let namedOnlyItem = try #require(initialMenu.item(withTitle: "Named Only"))
            #expect(namedOnlyItem.state == .off)
            #expect(namedOnlyItem.isEnabled)
            try dispatch(namedOnlyItem)
            #expect(window.libraryNamedOnly)

            let currentDirItem = try #require(initialMenu.item(withTitle: "Current Directory"))
            #expect(currentDirItem.state == .off)
            #expect(currentDirItem.isEnabled)
            try dispatch(currentDirItem)
            #expect(window.libraryCurrentDirectoryOnly)

            let missingWorkspacesItem = try #require(initialMenu.item(withTitle: "Show Missing Workspaces"))
            #expect(missingWorkspacesItem.state == .off)
            #expect(missingWorkspacesItem.isEnabled)
            try dispatch(missingWorkspacesItem)
            #expect(window.libraryShowMissingWorkspaces)

            let disabledSearch = try #require(initialMenu.item(withTitle: "Search File Contents"))
            #expect(!disabledSearch.isEnabled)

            let openItem = try #require(initialMenu.item(withTitle: "Open Pi Conversation…"))
            #expect(openItem.isEnabled)
            let addFolderItem = try #require(initialMenu.item(withTitle: "Add History Folder…"))
            #expect(addFolderItem.isEnabled)

            let revisionBefore = window.libraryScanRevision
            let refreshItem = try #require(initialMenu.item(withTitle: "Refresh History"))
            #expect(refreshItem.isEnabled)
            try dispatch(refreshItem)
            #expect(window.libraryScanRevision == revisionBefore + 1)

            window.conversationsSearchQuery = "  retry  "
            let searchableMenu = buildMenu()
            searchableMenu.update()
            let updatedGroupSubmenu = try #require(searchableMenu.item(withTitle: "Group by")?.submenu)
            updatedGroupSubmenu.update()
            #expect(updatedGroupSubmenu.item(withTitle: "Status")?.state == .on)
            #expect(searchableMenu.item(withTitle: "Named Only")?.state == .on)
            #expect(searchableMenu.item(withTitle: "Current Directory")?.state == .on)
            #expect(searchableMenu.item(withTitle: "Show Missing Workspaces")?.state == .on)
            let updatedSortSubmenu = try #require(searchableMenu.item(withTitle: "Sort Order")?.submenu)
            updatedSortSubmenu.update()
            #expect(updatedSortSubmenu.item(withTitle: "Thread")?.state == .on)

            let enabledSearch = try #require(searchableMenu.item(withTitle: "Search File Contents"))
            #expect(enabledSearch.isEnabled)
            try dispatch(enabledSearch)
            #expect(startSearchCalls == 1)

            let stopSearchMenu = buildMenu(activeSearch: true, hasResults: false)
            stopSearchMenu.update()
            let stopSearchItem = try #require(stopSearchMenu.item(withTitle: "Stop Content Search"))
            #expect(stopSearchItem.isEnabled)
            try dispatch(stopSearchItem)
            #expect(cancelSearchCalls == 1)

            let clearSearchMenu = buildMenu(activeSearch: true, hasResults: true)
            clearSearchMenu.update()
            let clearSearchItem = try #require(clearSearchMenu.item(withTitle: "Clear Content Search"))
            #expect(clearSearchItem.isEnabled)
            try dispatch(clearSearchItem)
            #expect(cancelSearchCalls == 2)

            #expect(await worker.commands.isEmpty)
        }
    }

    @Test func nativeComposerAttachmentMenuBuildsItemsAndDispatchesActions() throws {
        _ = NSApplication.shared
        var attachCalls = 0
        var insertCalls = 0
        var pasteCalls = 0

        let menu = ComposerAttachmentMenuBuilder.makeMenu(
            attachFile: { attachCalls += 1 },
            insertPath: { insertCalls += 1 },
            pasteImage: { pasteCalls += 1 }
        )
        menu.update()
        #expect(menu.items.map(\.title) == ["Attach File…", "Insert Path…", "Paste Image"])

        for (title, expectedAttach, expectedInsert, expectedPaste) in [
            ("Attach File…", 1, 0, 0),
            ("Insert Path…", 1, 1, 0),
            ("Paste Image", 1, 1, 1)
        ] {
            let item = try #require(menu.item(withTitle: title))
            #expect(item.isEnabled)
            let action = try #require(item.action)
            #expect(NSApplication.shared.sendAction(action, to: item.target, from: item))
            #expect(attachCalls == expectedAttach)
            #expect(insertCalls == expectedInsert)
            #expect(pasteCalls == expectedPaste)
        }
    }

    @Test func requestScopedComposerPickerPresentationTracksAnchorsSwitchingReopenAndStaleDismissal() async throws {
        let registry = SessionRegistry { _, _ in
            Issue.record("Picker presentation started Pi")
            throw CancellationError()
        }
        let window = WindowState(preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let owner = ComposerPickerPresentation()
        defer { owner.unbind() }

        window.composerPicker = .model
        owner.bind(to: window, showsThinking: true)
        let firstModel = try #require(owner.current)
        #expect(firstModel.picker == .model)
        #expect(firstModel.anchor == .model)
        #expect(firstModel.draftHandle == window.activeDraftHandle)

        window.composerPicker = .thinking
        try await eventually { owner.current?.picker == .thinking }
        let thinking = try #require(owner.current)
        #expect(thinking.anchor == .thinking)
        #expect(thinking.id != firstModel.id)

        owner.dismiss(id: firstModel.id)
        #expect(owner.current?.id == thinking.id)
        #expect(window.composerPicker == .thinking)

        owner.bind(to: window, showsThinking: false)
        let fallback = try #require(owner.current)
        #expect(fallback.picker == .thinking)
        #expect(fallback.anchor == .model)
        #expect(fallback.id != thinking.id)

        owner.dismiss(id: fallback.id)
        #expect(owner.current == nil)
        #expect(window.composerPicker == nil)

        window.composerPicker = .model
        try await eventually { owner.current?.picker == .model }
        let reopenedModel = try #require(owner.current)
        #expect(reopenedModel.anchor == .model)
        #expect(reopenedModel.id != firstModel.id)

        owner.dismiss(id: firstModel.id)
        #expect(owner.current?.id == reopenedModel.id)
        #expect(window.composerPicker == .model)

        window.draftText = "First draft"
        window.newConversation()
        try await eventually { owner.current == nil }
        window.composerPicker = .model
        try await eventually { owner.current?.draftHandle == window.activeDraftHandle }
        let secondDraftModel = try #require(owner.current)
        owner.dismiss(id: reopenedModel.id)
        #expect(owner.current?.id == secondDraftModel.id)
        #expect(window.composerPicker == .model)
    }

    @Test func requestScopedWindowSheetPresentationPreservesSwitchingAndDismissLifecycle() {
        let registry = SessionRegistry { _, _ in
            Issue.record("Sheet presentation started Pi")
            throw CancellationError()
        }
        let window = WindowState(preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let sheetOwner = WindowSheetPresentation()

        #expect(!sheetOwner.isHostMounted)
        #expect(sheetOwner.presented == nil)

        window.presentation = .tree
        sheetOwner.sync(requested: window.presentation)
        #expect(sheetOwner.isHostMounted)
        #expect(sheetOwner.presented == .tree)

        window.presentation = .fork
        sheetOwner.sync(requested: window.presentation)
        #expect(sheetOwner.isHostMounted)
        #expect(sheetOwner.presented == .fork)

        sheetOwner.handleDismiss(requested: window.presentation)
        #expect(sheetOwner.isHostMounted)
        #expect(sheetOwner.presented == .fork)

        window.presentation = nil
        sheetOwner.sync(requested: window.presentation)
        #expect(sheetOwner.isHostMounted)
        #expect(sheetOwner.presented == nil)

        sheetOwner.handleDismiss(requested: window.presentation)
        #expect(!sheetOwner.isHostMounted)

        window.presentation = .compact
        sheetOwner.sync(requested: window.presentation)
        #expect(sheetOwner.isHostMounted)
        #expect(sheetOwner.presented == .compact)
        sheetOwner.sheetDidChange(nil, windowState: window)
        #expect(window.presentation == nil)
        #expect(sheetOwner.presented == nil)
        #expect(sheetOwner.isHostMounted)
        sheetOwner.handleDismiss(requested: window.presentation)
        #expect(!sheetOwner.isHostMounted)
    }

    @Test func nativeFileDropExtractsAndValidatesFileURLsOnly() {
        let fileA = URL(fileURLWithPath: "/tmp/a.txt")
        let fileB = URL(fileURLWithPath: "/tmp/b.png")
        let webURL = URL(string: "https://example.com/file.txt")!

        #expect(ComposerFileDrop.validatedFileURLs(from: []) == nil)
        #expect(ComposerFileDrop.validatedFileURLs(from: [webURL]) == nil)
        #expect(ComposerFileDrop.validatedFileURLs(from: [fileA, webURL]) == nil)
        #expect(ComposerFileDrop.validatedFileURLs(from: [fileA, fileB]) == [fileA, fileB])

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        board.clearContents()
        #expect(!ComposerFileDrop.canAcceptDrag(from: board))
        #expect(ComposerFileDrop.fileURLs(from: board) == nil)

        board.clearContents()
        board.setString("hello", forType: .string)
        #expect(!ComposerFileDrop.canAcceptDrag(from: board))
        #expect(ComposerFileDrop.fileURLs(from: board) == nil)

        board.clearContents()
        board.writeObjects([webURL as NSURL])
        #expect(!ComposerFileDrop.canAcceptDrag(from: board))
        #expect(ComposerFileDrop.fileURLs(from: board) == nil)

        board.clearContents()
        board.writeObjects([fileA as NSURL, fileB as NSURL])
        #expect(ComposerFileDrop.canAcceptDrag(from: board))
        #expect(ComposerFileDrop.fileURLs(from: board) == [fileA, fileB])
    }

    @Test func dayChangeObserverRefreshesOnReactivationAndIgnoresRedundantTransitions() async throws {
        let center = NotificationCenter()
        let observer = DayChangeObserver(notificationCenter: center)
        defer { observer.stop() }
        var refreshes = 0

        observer.update(active: true) { refreshes += 1 }
        #expect(refreshes == 0)

        observer.update(active: true) { refreshes += 1 }
        #expect(refreshes == 0)

        center.post(name: .NSCalendarDayChanged, object: nil)
        try await eventually { refreshes == 1 }

        observer.update(active: false) { refreshes += 1 }
        #expect(refreshes == 1)

        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        try await Task.sleep(for: .milliseconds(20))
        #expect(refreshes == 1)

        observer.update(active: true) { refreshes += 1 }
        #expect(refreshes == 2)

        observer.update(active: true) { refreshes += 1 }
        #expect(refreshes == 2)

        observer.stop()
        #expect(refreshes == 2)

        observer.update(active: true) { refreshes += 1 }
        #expect(refreshes == 3)

        let initiallyEmpty = DayChangeObserver(notificationCenter: center)
        defer { initiallyEmpty.stop() }
        var initialRefreshes = 0
        initiallyEmpty.update(active: false) { initialRefreshes += 1 }
        #expect(initialRefreshes == 0)
        initiallyEmpty.update(active: true) { initialRefreshes += 1 }
        #expect(initialRefreshes == 1)
    }

    @Test func nativePopupMenuLocationUsesMouseEventOrFallsBackToKeyWindow() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let contentView = try #require(window.contentView)

        let mouseEvent = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: 42, y: 18),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 0
        ))
        let mouseLocation = try #require(NativePopupMenu.popupLocation(
            currentEvent: mouseEvent,
            keyWindow: nil,
            mouseLocation: .zero
        ))
        #expect(mouseLocation.view === contentView)
        #expect(mouseLocation.point == contentView.convert(NSPoint(x: 42, y: 18), from: nil))

        let keyEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: " ",
            charactersIgnoringModifiers: " ",
            isARepeat: false,
            keyCode: 49
        ))
        let screenPoint = NSPoint(x: 160, y: 150)
        let fallbackLocation = try #require(NativePopupMenu.popupLocation(
            currentEvent: keyEvent,
            keyWindow: window,
            mouseLocation: screenPoint
        ))
        let expectedWindowPoint = window.convertPoint(fromScreen: screenPoint)
        #expect(fallbackLocation.view === contentView)
        #expect(fallbackLocation.point == contentView.convert(expectedWindowPoint, from: nil))
        #expect(NativePopupMenu.popupLocation(currentEvent: nil, keyWindow: nil, mouseLocation: .zero) == nil)
    }

    @Test func applicationStateConsumesInitialPreferencesOnce() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "RedEyeTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PreferencesStore(fileURL: root.appending(path: "preferences.json"))
        let expected = AppPreferences(
            showConversations: false,
            conversationsWidth: 310,
            showSessionInfo: true,
            sessionInfoWidth: 340,
            extraSessionRoots: ["/tmp/extra-roots"]
        )
        try store.save(expected)

        let application = RedEyeApplicationState(preferencesStore: store)
        let first = try #require(application.consumeInitialPreferences())
        #expect(first == expected)
        #expect(application.consumeInitialPreferences() == nil)

        let window = WindowState(
            preferences: first,
            preferencesStore: nil,
            sessionRegistry: application.registry,
            libraryEnvironment: [:],
            application: application
        )
        #expect(window.preferences == expected)
    }

    @Test func windowSheetPresentationSkipsRedundantNilSyncMutations() {
        let sheetOwner = WindowSheetPresentation()
        let mutations = OSAllocatedUnfairLock(initialState: 0)

        withObservationTracking {
            _ = (sheetOwner.isHostMounted, sheetOwner.presented)
        } onChange: {
            mutations.withLock { $0 += 1 }
        }
        sheetOwner.sync(requested: nil)
        #expect(mutations.withLock { $0 } == 0)
        #expect(!sheetOwner.isHostMounted)
        #expect(sheetOwner.presented == nil)

        sheetOwner.sync(requested: .tree)
        #expect(mutations.withLock { $0 } == 1)
        #expect(sheetOwner.isHostMounted)
        #expect(sheetOwner.presented == .tree)

        mutations.withLock { $0 = 0 }
        withObservationTracking {
            _ = (sheetOwner.isHostMounted, sheetOwner.presented)
        } onChange: {
            mutations.withLock { $0 += 1 }
        }
        sheetOwner.sync(requested: .tree)
        #expect(mutations.withLock { $0 } == 0)

        sheetOwner.sync(requested: nil)
        #expect(mutations.withLock { $0 } == 1)
        #expect(sheetOwner.presented == nil)
    }

    @Test func composerPickerPresentationSkipsRedundantNilReconciliationMutations() async throws {
        let registry = SessionRegistry { _, _ in
            Issue.record("Picker presentation started Pi")
            throw CancellationError()
        }
        let window = WindowState(preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let owner = ComposerPickerPresentation()
        defer { owner.unbind() }
        let mutations = OSAllocatedUnfairLock(initialState: 0)

        withObservationTracking {
            _ = owner.current
        } onChange: {
            mutations.withLock { $0 += 1 }
        }
        owner.bind(to: window, showsThinking: true)
        #expect(mutations.withLock { $0 } == 0)
        #expect(owner.current == nil)

        owner.bind(to: window, showsThinking: false)
        #expect(mutations.withLock { $0 } == 0)
        #expect(owner.current == nil)

        window.composerPicker = .model
        try await eventually { owner.current?.picker == .model }
        let modelRequest = try #require(owner.current)
        #expect(mutations.withLock { $0 } == 1)
        #expect(modelRequest.anchor == .model)

        window.composerPicker = .thinking
        try await eventually { owner.current?.picker == .thinking }
        let thinkingRequest = try #require(owner.current)
        #expect(thinkingRequest.anchor == .model)

        owner.dismiss(id: thinkingRequest.id)
        #expect(owner.current == nil)
        #expect(window.composerPicker == nil)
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
