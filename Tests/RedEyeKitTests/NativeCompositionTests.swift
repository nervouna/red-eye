import AppKit
import SwiftUI
import Testing
@testable import RedEyeKit

@MainActor
@Suite(.serialized)
struct NativeCompositionTests {
    @Test func firstEditExpansionShowsBothDiffLines() async throws {
        let oldText = #"let title = "Note""#
        let newText = #"let title = "North trail""#
        let presentation = ToolStepPresentation.build(toolName: "edit", arguments: .object([
            "path": .string("Sources/Summary.swift"),
            "edits": .array([.object(["oldText": .string(oldText), "newText": .string(newText)])])
        ]), argumentsText: "")
        let card = ToolCardModel(id: "edit", name: "edit", target: presentation.target, arguments: "", output: "",
                                 result: [.text(id: "result", text: "Updated Sources/Summary.swift.")],
                                 status: .finished, presentation: presentation)
        let reading = TranscriptReadingState()
        let host = NSHostingView(rootView: ToolStepCardView(card: card, reading: reading))
        let window = offscreenWindow(host, size: NSSize(width: 720, height: 300))
        defer { window.contentView = nil }

        let collapsedHeight = host.fittingSize.height
        #expect(collapsedHeight > 0)
        #expect(!descendants(of: host).contains { ($0 as? NSScrollView)?.hasHorizontalScroller == true })
        let collapsedText = selectableText(in: host)
        #expect(!collapsedText.contains(oldText))
        #expect(!collapsedText.contains(newText))
        #expect(!collapsedText.contains("Updated Sources/Summary.swift."))
        reading.toggleTool(card.id)
        try await settleLayout(in: host) { selectableText(in: host).contains("Updated Sources/Summary.swift.") }

        let expandedText = selectableText(in: host)
        #expect(host.fittingSize.height > collapsedHeight)
        #expect(expandedText.contains(oldText))
        #expect(expandedText.contains(newText))
        for line in [oldText, newText] {
            let element = try #require(accessibilityElements(in: host).first { $0.accessibilityValue() as? String == line })
            let range = NSRange(location: 0, length: line.utf16.count)
            #expect(element.accessibilityString(for: range) == line,
                    "\(type(of: element)) role \(String(describing: element.accessibilityRole())), characters \(element.accessibilityNumberOfCharacters())")
        }
        #expect(!window.isVisible)
    }

    @Test func nestedToolCallsRenderStepBadgeAndExpandInsideParentCard() async throws {
        let nestedRead = ToolStepPresentation.build(
            toolName: "read",
            arguments: .object(["path": .string("Sources/Alpha.swift")]),
            argumentsText: ""
        )
        let nestedBash = ToolStepPresentation.build(
            toolName: "bash",
            arguments: .object(["command": .string("echo nested-ok")]),
            argumentsText: ""
        )
        let parentPresentation = ToolStepPresentation.build(
            toolName: "codemode",
            arguments: .object(["code": .string("read('Sources/Alpha.swift')")]),
            argumentsText: ""
        )
        let card = ToolCardModel(
            id: "parent-cm",
            name: "codemode",
            target: parentPresentation.target,
            arguments: "",
            output: "",
            result: [.text(id: "res", text: "parent done")],
            status: .finished,
            presentation: parentPresentation,
            nestedCalls: [
                ToolCardModel(
                    id: "cm/1",
                    name: "read",
                    target: nestedRead.target,
                    arguments: "",
                    output: "",
                    result: nil,
                    status: .finished,
                    presentation: nestedRead
                ),
                ToolCardModel(
                    id: "cm/2",
                    name: "bash",
                    target: nestedBash.target,
                    arguments: "",
                    output: "",
                    result: nil,
                    status: .finished,
                    presentation: nestedBash
                )
            ],
            nestedCallsTruncated: true
        )
        let reading = TranscriptReadingState()
        let host = NSHostingView(rootView: ToolStepCardView(card: card, reading: reading))
        let window = offscreenWindow(host, size: NSSize(width: 720, height: 400))
        defer { window.contentView = nil }

        let collapsedHeight = host.fittingSize.height
        #expect(collapsedHeight > 0)
        #expect(!selectableText(in: host).contains("parent done"))
        #expect(!selectableText(in: host).contains("Some nested steps were omitted by Pi."))
        #expect(!selectableText(in: host).contains("Sources/Alpha.swift"))

        reading.toggleTool(card.id)
        try await settleLayout(in: host, description: "expanded parent shows truncation note and output") {
            let values = selectableText(in: host)
            return values.contains("parent done")
                && values.contains("Some nested steps were omitted by Pi.")
        }
        let expandedParentHeight = host.fittingSize.height
        #expect(expandedParentHeight > collapsedHeight)

        reading.toggleTool("cm/1")
        try await settleLayout(in: host, description: "nested child card expands inside parent") {
            selectableText(in: host).contains("Sources/Alpha.swift")
        }
        #expect(host.fittingSize.height > expandedParentHeight)
        #expect(!window.isVisible)
    }

    @Test func richConversationFitsWhenNativeSplitCollapsesAndReopens() async throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "summary.jsonl")
        let header = try JSONEncoder().encode(["type": "session", "id": "summary", "cwd": directory.path])
        let history = """

        {"type":"session_info","id":"title","name":"Make the summary view readable when the title is long and the window is narrow"}
        {"type":"message","id":"u","parentId":"title","message":{"role":"user","content":"How should the summary read?"}}
        {"type":"message","id":"a","parentId":"u","message":{"role":"assistant","content":[{"type":"thinking","thinking":"Keep the location and observation together."},{"type":"text","text":"Start with the location.\\n\\n| Field | Example |\\n| --- | --- |\\n| Location | North trail |\\n\\n```swift\\nlet title = \\"North trail\\"\\n```"},{"type":"toolCall","id":"edit1","name":"edit","arguments":{"path":"Sources/Summary.swift","edits":[{"oldText":"let title = \\"Note\\"","newText":"let title = \\"North trail\\""}]}}]}}
        {"type":"message","id":"e","parentId":"a","message":{"role":"toolResult","toolCallId":"edit1","toolName":"edit","content":"Updated Sources/Summary.swift."}}

        """
        try (header + Data(history.utf8)).write(to: file)
        let registry = SessionRegistry { _, _ in
            Issue.record("Offscreen preview started Pi")
            throw CancellationError()
        }
        let state = WindowState(preferences: .init(showSessionInfo: true), preferencesStore: nil, sessionRegistry: registry,
                                libraryEnvironment: ["PI_CODING_AGENT_SESSION_DIR": directory.path])
        let row = LibraryConversationRow(identity: .saved(profileRoot: directory.path, canonicalFilePath: file.path),
                                         sessionFile: file, title: file.lastPathComponent, status: .saved, lastUpdated: .distantPast)
        await state.activateLibraryRow(row)
        state.draftText = "Draft to keep"
        state.composerDidPresent()
        let host = NSHostingView(rootView: RedEyeRootView(windowState: state))
        let window = offscreenWindow(host, size: NSSize(width: 1280, height: 660))
        defer { window.contentView = nil }

        func verifySplitFits(width: CGFloat, conversations: PanelDisplayMode, sessionInfo: PanelDisplayMode) async throws {
            window.setContentSize(NSSize(width: width, height: 660))
            try await settleLayout(in: host, description: "\(width) pt, \(conversations)/\(sessionInfo)") {
                let hasSidebar = hasSidebarFilter(in: host)
                let hasInspector = hasInspectorView(in: host, width: state.effectiveLayout.sessionInfoWidth)
                return state.windowWidth == width
                    && host.bounds.width == width
                    && state.effectiveLayout.conversations == conversations
                    && state.effectiveLayout.sessionInfo == sessionInfo
                    && hasSidebar == (conversations != .collapsed)
                    && hasInspector == (sessionInfo != .collapsed)
            }
            #expect(splitView(in: host) == nil)
            let editor = try #require(descendants(of: host).compactMap { $0 as? NSTextView }
                .first { $0.accessibilityLabel() == "Message composer" })
            #expect(host.convert(editor.bounds, from: editor).maxX <= host.bounds.maxX)
            #expect(editor.string == "Draft to keep")
        }

        func verifyDisclosures() async throws {
            try await settleLayout(in: host, description: "expanded Thought and edit") {
                let text = selectableText(in: host)
                return text.contains("Keep the location and observation together.") && text.contains(#"let title = "Note""#)
            }
        }

        try await verifySplitFits(width: 1280, conversations: .inline, sessionInfo: .inline)
        try await settleLayout(in: host, description: "rich transcript") {
            let transcript = selectableText(in: host)
            return transcript.contains("Example") && transcript.contains(#"let title = "North trail""#)
        }
        let assistant = try #require(state.session.transcript.rows.first { $0.id == .entry("a") })
        guard case let .assistant(blocks, _, _, _) = assistant.content else {
            Issue.record("Missing assistant blocks in the saved preview")
            return
        }
        let thought = try #require(blocks.first)
        let tool = try #require(blocks.last)
        state.transcriptReading.toggleThought(thought.id)
        state.transcriptReading.toggleTool(tool.id)
        try await verifyDisclosures()

        state.preferences.conversationsWidth = 250
        try await verifySplitFits(width: 720, conversations: .collapsed, sessionInfo: .collapsed)
        try await verifyDisclosures()
        state.toggleSessionInfo()
        #expect(state.effectiveLayout.sessionInfo == .overlay)
        try await verifySplitFits(width: 720, conversations: .collapsed, sessionInfo: .overlay)
        try await verifySplitFits(width: 480, conversations: .collapsed, sessionInfo: .overlay)
        try await verifySplitFits(width: 1280, conversations: .inline, sessionInfo: .inline)
        try await verifyDisclosures()
        #expect(state.isSelected(row))
        #expect(!window.isVisible)
    }

    @Test func nativeComposerKeepsEditingPositionThroughSplitResize() async throws {
        let draft = "A🧭 north trail"
        let registry = SessionRegistry { _, _ in
            Issue.record("Offscreen draft started Pi")
            throw CancellationError()
        }
        let state = WindowState(draftText: draft, preferences: .init(showConversations: false, showSessionInfo: false),
                                preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let handle = state.activeDraftHandle
        let host = NSHostingView(rootView: RedEyeRootView(windowState: state))
        let window = offscreenWindow(host, size: NSSize(width: 1280, height: 660))
        defer { window.contentView = nil }

        func composer() -> NSTextView? {
            descendants(of: host).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Message composer" }
        }

        func resize(to width: CGFloat, conversations: PanelDisplayMode = .collapsed, text: String? = nil) async throws -> NSTextView {
            window.setContentSize(NSSize(width: width, height: 660))
            try await settleLayout(in: host, description: "composer at \(width) pt, \(conversations)") {
                guard let editor = composer() else { return false }
                let editorFrame = host.convert(editor.bounds, from: editor)
                let expectedLeadingOffset = conversations == .inline ? state.effectiveLayout.conversationsWidth : 0
                return state.windowWidth == width
                    && host.bounds.width == width
                    && state.effectiveLayout.conversations == conversations
                    && editorFrame.minX >= expectedLeadingOffset
                    && editorFrame.maxX <= width
                    && (text == nil || editor.string == text)
            }
            #expect(splitView(in: host) == nil)
            return try #require(composer())
        }

        let cases = [
            (width: CGFloat(700), selection: NSRange(location: 4, length: 5), insertion: "south", expected: "A🧭 south trail"),
            (width: CGFloat(1280), selection: NSRange(location: 12, length: 0), insertion: "-", expected: "A🧭 north tr-ail")
        ]
        var editor = try await resize(to: 1280, text: draft)
        for item in cases {
            state.draftText = draft
            try await settleLayout(in: host, description: "original draft") { editor.string == draft }
            try #require(window.makeFirstResponder(editor))
            try #require(window.firstResponder === editor)
            editor.setSelectedRange(item.selection)
            try #require(editor.selectedRange() == item.selection)

            editor = try await resize(to: item.width, text: draft)
            #expect(window.firstResponder === editor)
            #expect(editor.selectedRange() == item.selection)
            editor.insertText(item.insertion, replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(editor.string == item.expected)
            #expect(state.draftText == item.expected)
            #expect(state.activeDraftHandle == handle)
        }

        state.draftText = draft
        state.preferences.showConversations = true
        editor = try await resize(to: 1280, conversations: .inline, text: draft)
        try #require(window.makeFirstResponder(editor))
        editor.setMarkedText("候補", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: 4, length: 5))
        try #require(editor.hasMarkedText())
        editor = try await resize(to: 480, conversations: .collapsed)
        #expect(window.firstResponder === editor)
        #expect(editor.hasMarkedText())
        #expect(editor.markedRange() == NSRange(location: 4, length: 2))
        #expect(editor.string == "A🧭 候補 trail")
        #expect(state.draftText == draft)
        editor.insertText("南", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!editor.hasMarkedText())
        #expect(editor.string == "A🧭 南 trail")
        #expect(state.draftText == "A🧭 南 trail")
        #expect(state.activeDraftHandle == handle)
        #expect(!window.isVisible)
    }

    @Test func incomingQueueAndDialogPreserveTheDraftEditor() async throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "live.jsonl")
        let worker = ScriptedSessionWorker(generation: 1, file: file)
        let registry = SessionRegistry(workerFactory: { _, _ in worker })
        let draft = "Draft to keep"
        let state = WindowState(draftText: draft, preferences: .init(showConversations: false), preferencesStore: nil,
                                sessionRegistry: registry, libraryEnvironment: [:])
        let session = state.session
        session.resumeSavedSession(sessionFile: file, workingDirectory: directory)
        await session.waitForLaunch()
        await session.waitForReconciliation()
        let host = NSHostingView(rootView: ConversationWorkspaceView(windowState: state))
        let window = offscreenWindow(host, size: NSSize(width: 1000, height: 700))
        defer { window.contentView = nil }

        func composer() -> NSTextView? {
            descendants(of: host).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Message composer" }
        }

        try await settleLayout(in: host, description: "idle composer") { composer()?.string == draft }
        let editor = try #require(composer())
        let transcript = try #require(descendants(of: host).compactMap { $0 as? NSScrollView }.first {
            $0 !== editor.enclosingScrollView && $0.bounds.height > 200
        })
        let idleHeight = transcript.documentVisibleRect.height
        try #require(window.makeFirstResponder(editor))
        let selection = NSRange(location: 9, length: 4)
        editor.setSelectedRange(selection)

        await worker.emit(.queueUpdate(steering: [], followUp: ["Next turn"]))
        try await settleLayout(in: host, description: "incoming queue reduces the transcript viewport") {
            transcript.documentVisibleRect.height < idleHeight
        }
        let queuedHeight = transcript.documentVisibleRect.height
        await worker.publish(.inbound(.extensionUIRequest(.confirm(id: "confirm", title: "Continue with the plan?", message: "", timeout: nil))))
        try await settleLayout(in: host, description: "incoming dialog reduces the transcript viewport further") {
            transcript.documentVisibleRect.height < queuedHeight
        }
        #expect(window.firstResponder === editor)
        #expect(editor.selectedRange() == selection)

        let dialog = try #require(session.controls.blockingDialogs.first)
        session.cancelDialog(dialog.id)
        await worker.emit(.queueUpdate(steering: [], followUp: []))
        try await settleLayout(in: host, description: "clearing activity restores the transcript viewport") {
            transcript.documentVisibleRect.height == idleHeight
        }
        #expect(composer() === editor)
        #expect(window.firstResponder === editor)
        #expect(editor.selectedRange() == selection)
        #expect(state.draftText == draft)
        #expect(!window.isVisible)
        await registry.shutdownAllWorkers()
    }

    @Test(arguments: [ComposerStarter.commands, .shell])
    func sameStarterReopensAndAcceptsTheHighlightedOption(_ starter: ComposerStarter) async throws {
        let registry = SessionRegistry { _, _ in
            Issue.record("Completion started Pi")
            throw CancellationError()
        }
        let suffix = "🧭 trail"
        let state = WindowState(draftText: suffix, preferences: .init(showSessionInfo: false), preferencesStore: nil,
                                sessionRegistry: registry, libraryEnvironment: [:])
        state.selectProjectFolder(FileManager.default.temporaryDirectory)
        let session = state.session
        let interaction = OffscreenCompletion(state: state)
        let host = NSHostingView(rootView: OffscreenCompletionHost(interaction: interaction))
        let window = offscreenWindow(host, size: NSSize(width: 720, height: 400))
        defer { window.contentView = nil }

        let draft = "\(starter.rawValue) \(suffix)"
        interaction.starterRequest = ComposerStarterRequest(starter: starter)
        try await settleLayout(in: host, description: "initial starter choices can be navigated") {
            interaction.popovers.handle(.moveDown)
        }
        #expect(state.draftText == draft)
        #expect(interaction.cursorOffset == 1)

        let firstPresentation = try #require(interaction.popovers.presentedPanel).$isPresented
        if starter == .commands {
            firstPresentation.wrappedValue = false
        } else {
            try #require(interaction.popovers.dismissCompletion())
        }
        render(host)
        #expect(!interaction.popovers.handle(.accept))
        #expect(state.draftText == draft)
        #expect(interaction.cursorOffset == 1)

        interaction.starterRequest = ComposerStarterRequest(starter: starter)
        try await settleLayout(in: host, description: "same-token choices can be navigated again") {
            interaction.popovers.handle(.moveDown)
        }
        #expect(state.draftText == draft)
        #expect(interaction.cursorOffset == 1)
        firstPresentation.wrappedValue = false
        if starter == .commands {
            try #require(interaction.popovers.handle(.moveDown))
            try #require(interaction.popovers.handle(.moveDown))
            try #require(interaction.popovers.handle(.accept))
            try await settleLayout(in: host, description: "/session opens Session Info") { state.contextFocusRequest == 1 }
            #expect(state.draftText == suffix)
        } else {
            try #require(interaction.popovers.handle(.accept))
            try await settleLayout(in: host, description: "shell option inserts the second prefix") {
                state.draftText == "!! \(suffix)"
            }
            #expect(interaction.cursorOffset == 3)
        }
        #expect(state.session === session)
        #expect(session.controls.workerPhase == .dormant)
        #expect(!window.isVisible)
    }

    @Test func nativeScrollReadingPositionSurvivesSplitChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "trail.jsonl")
        let header = try JSONEncoder().encode(["type": "session", "id": "trail", "cwd": directory.path])
        func writeMessages(through end: Int) throws {
            let messages = (1...end).map { index in
                let parent = index == 1 ? "null" : "\"m\(index - 1)\""
                return """
                {"type":"message","id":"m\(index)","parentId":\(parent),"message":{"role":"user","content":"Trail entry \(index)"}}
                """
            }
            try (header + Data(("\n" + messages.joined(separator: "\n") + "\n").utf8)).write(to: file)
        }
        try writeMessages(through: 45)
        let registry = SessionRegistry { _, _ in
            Issue.record("Offscreen preview started Pi")
            throw CancellationError()
        }
        let state = WindowState(preferences: .init(), preferencesStore: nil, sessionRegistry: registry,
                                libraryEnvironment: ["PI_CODING_AGENT_SESSION_DIR": directory.path])
        let row = LibraryConversationRow(identity: .saved(profileRoot: directory.path, canonicalFilePath: file.path),
                                         sessionFile: file, title: file.lastPathComponent, status: .saved, lastUpdated: .distantPast)
        await state.activateLibraryRow(row)
        state.composerDidPresent()
        let host = NSHostingView(rootView: RedEyeRootView(windowState: state))
        let window = offscreenWindow(host, size: NSSize(width: 1280, height: 800))
        defer { window.contentView = nil }

        func hasSidebarFilter() -> Bool {
            self.hasSidebarFilter(in: host)
        }
        func hasInspector() -> Bool {
            self.hasInspectorView(in: host, width: state.effectiveLayout.sessionInfoWidth)
        }
        func transcript() -> NSScrollView? {
            descendants(of: host).compactMap { $0 as? NSScrollView }.first {
                ($0.documentView?.bounds.height ?? 0) > 2 * $0.documentVisibleRect.height && $0.verticalScroller != nil
            }
        }
        func visibleRows() -> [String] {
            guard let scroll = transcript() else { return [] }
            let clip = scroll.contentView
            let viewport = window.convertToScreen(clip.convert(clip.bounds, to: nil))
            let rows: [(text: String, top: CGFloat)] = accessibilityElements(in: host).compactMap { element in
                guard let text = element.accessibilityValue() as? String, text.hasPrefix("Trail entry ") else { return nil }
                let frame = element.accessibilityFrame()
                guard frame.intersection(viewport).height > 1 else { return nil }
                return (text, frame.maxY)
            }
            return rows.sorted { $0.top > $1.top }.map(\.text)
        }

        func settleViewport(_ description: String, until ready: ([String]) -> Bool) async throws {
            var previous: [String] = []
            try await settleLayout(in: host, description: description) {
                let rows = visibleRows()
                defer { previous = rows }
                return rows == previous && ready(rows)
            }
        }
        func anchorContext() -> String {
            "saved \(String(describing: state.transcriptReading.anchor)), scroll \(String(describing: transcript()?.documentVisibleRect))"
        }

        try await settleViewport("initial tail") { rows in
            state.effectiveLayout.conversations == .inline
                && hasSidebarFilter()
                && !hasInspector()
                && rows.contains("Trail entry 45")
        }
        #expect(splitView(in: host) == nil)
        let scroll = try #require(transcript())
        let scrollbar = try #require(scroll.verticalScroller)
        scrollbar.setAccessibilityValue(NSNumber(value: 0.4))
        try await settleViewport("middle rows") { rows in
            rows.count >= 5 && !rows.contains("Trail entry 45") && !rows.contains("Trail entry 1")
        }
        let first = try #require(visibleRows().first)

        let beforeHide = anchorContext()
        state.toggleConversations()
        try await settleViewport("sidebar hidden, top row \(first), \(beforeHide)") { rows in
            state.effectiveLayout.conversations == .collapsed
                && !hasSidebarFilter()
                && rows.first == first
        }

        let beforeShow = anchorContext()
        state.toggleConversations()
        try await settleViewport("sidebar visible, top row \(first), \(beforeShow)") { rows in
            state.effectiveLayout.conversations == .inline
                && hasSidebarFilter()
                && rows.first == first
        }
        state.preferences.conversationsWidth = 250
        window.setContentSize(NSSize(width: 720, height: 800))
        try await settleViewport("narrow split, top row \(first), \(anchorContext())") { rows in
            state.windowWidth == 720
                && state.effectiveLayout.conversations == .overlay
                && hasSidebarFilter()
                && !hasInspector()
                && transcript()?.bounds.width == 720
                && rows.first == first
        }
        state.toggleSessionInfo()
        #expect(state.effectiveLayout.sessionInfo == .overlay)
        try await settleLayout(in: host, description: "inspector overlay, top row \(first)") {
            state.effectiveLayout.conversations == .collapsed
                && state.effectiveLayout.sessionInfo == .overlay
                && !hasSidebarFilter()
                && hasInspector()
                && visibleRows().first == first
        }
        state.dismissOverlay(.sessionInfo)

        func reload(through end: Int) async throws {
            try writeMessages(through: end)
            state.session.previewSavedSession(sessionFile: file)
            await state.session.waitForPreviewLoad()
            #expect(state.session.transcript.rows.last?.id == .entry("m\(end)"))
        }
        try await reload(through: 46)
        try await settleLayout(in: host, description: "new row arrives while reading") {
            visibleRows().first == first && !visibleRows().contains("Trail entry 46")
        }
        let tailScrollbar = try #require(transcript()?.verticalScroller)
        tailScrollbar.setAccessibilityValue(NSNumber(value: 1))
        try await settleViewport("return to tail") { rows in
            rows.contains("Trail entry 46") && tailScrollbar.doubleValue > 0.99
        }
        let beforeGrow = anchorContext()
        window.setContentSize(NSSize(width: 1280, height: 800))
        try await settleViewport("wide split returns at tail, \(beforeGrow)") { rows in
            state.windowWidth == 1280
                && state.effectiveLayout.conversations == .inline
                && hasSidebarFilter()
                && !hasInspector()
                && rows.contains("Trail entry 46")
        }
        let beforeAppend = anchorContext()
        try await reload(through: 47)
        try await settleViewport("tail follows new row, before growing \(beforeGrow), before appending \(beforeAppend)") {
            $0.contains("Trail entry 47")
        }
        #expect(splitView(in: host) == nil)
        #expect(state.isSelected(row))
        #expect(!window.isVisible)
    }

    @Test func bareWelcomeOmitsIdleScrollViewAndPreservesEditorHitTesting() async throws {
        let registry = SessionRegistry { _, _ in
            Issue.record("Bare welcome started Pi")
            throw CancellationError()
        }
        let state = WindowState(preferences: .init(showConversations: false, showSessionInfo: false),
                                preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let host = NSHostingView(rootView: RedEyeRootView(windowState: state))
        let window = offscreenWindow(host, size: NSSize(width: 900, height: 700))
        defer { window.contentView = nil }

        try await settleLayout(in: host, description: "bare welcome stage without scroll view") {
            guard let editor = descendants(of: host).compactMap({ $0 as? NSTextView })
                .first(where: { $0.accessibilityLabel() == "Message composer" }) else { return false }
            let scrollViews = descendants(of: host).compactMap { $0 as? NSScrollView }
            return scrollViews.count == 1 && scrollViews.first === editor.enclosingScrollView
        }

        let editor = try #require(descendants(of: host).compactMap { $0 as? NSTextView }
            .first { $0.accessibilityLabel() == "Message composer" })
        let dropView = try #require(descendants(of: host).first {
            $0 !== editor && $0.registeredDraggedTypes.contains(.fileURL)
        })
        let centerInHost = host.convert(NSPoint(x: editor.bounds.midX, y: editor.bounds.midY), from: editor)
        #expect(host.hitTest(centerInHost) !== dropView)
        #expect(!editor.isDescendant(of: dropView))
        #expect(window.makeFirstResponder(editor))
        #expect(window.firstResponder === editor)

        window.setContentSize(NSSize(width: 900, height: 320))
        try await settleLayout(in: host, description: "compact height mounts welcome scroll view") {
            let scrollViews = descendants(of: host).compactMap { $0 as? NSScrollView }
            return scrollViews.count == 2
        }
        #expect(!window.isVisible)
    }

    @Test func deferredWorkspaceTasksRunOnlyAfterComposerPresentation() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let project = root.appending(path: ".pi", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"defaultProvider":"local","defaultModel":"deferred-model"}"#.utf8)
            .write(to: project.appending(path: "settings.json"))
        let file = root.appending(path: "small.jsonl")
        try Data().write(to: file)

        let worker = ScriptedSessionWorker(generation: 1, file: file)
        let registry = SessionRegistry { _, _ in worker }
        let state = WindowState(preferences: .init(showConversations: false, showSessionInfo: false),
                                preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let session = state.openSavedSession(sessionFile: file, workingDirectory: root)
        await session.waitForLaunch()
        await session.waitForReconciliation()

        let host = NSHostingView(rootView: ConversationWorkspaceView(windowState: state))
        let window = offscreenWindow(host, size: NSSize(width: 900, height: 700))
        defer { window.contentView = nil }

        try await Task.sleep(for: .milliseconds(50))
        render(host)
        #expect(!state.hasPresentedComposer)
        #expect(session.offlineOptions.defaultModel == nil)
        #expect(session.contextUsage.lifetimeUsage == nil)

        state.composerDidPresent()
        try await settleLayout(in: host, description: "post-presentation tasks refresh offline catalog and small context") {
            session.offlineOptions.defaultModel?.id == "local/deferred-model" && session.contextUsage.lifetimeUsage != nil
        }
        #expect(!window.isVisible)
        await registry.shutdownAllWorkers()
    }

    @Test func composerEditorPreservesIdentityWhenCompletionMountsAndDismisses() async throws {
        let registry = SessionRegistry { _, _ in
            Issue.record("Completion test started Pi")
            throw CancellationError()
        }
        let state = WindowState(preferences: .init(showConversations: false, showSessionInfo: false),
                                preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let host = NSHostingView(rootView: ConversationWorkspaceView(windowState: state))
        let window = offscreenWindow(host, size: NSSize(width: 900, height: 700))
        defer { window.contentView = nil }

        func composer() -> NSTextView? {
            descendants(of: host).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Message composer" }
        }

        try await settleLayout(in: host, description: "empty composer ready") { composer() != nil }
        let originalEditor = try #require(composer())
        try #require(window.makeFirstResponder(originalEditor))
        try #require(window.firstResponder === originalEditor)

        originalEditor.insertText("/", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settleLayout(in: host, description: "slash draft mounts completion") {
            state.draftText == "/"
                && originalEditor.delegate?.textView?(originalEditor, doCommandBy: #selector(NSResponder.cancelOperation(_:))) == true
        }
        #expect(composer() === originalEditor)
        #expect(window.firstResponder === originalEditor)
        render(host)
        #expect(originalEditor.delegate?.textView?(originalEditor, doCommandBy: #selector(NSResponder.cancelOperation(_:))) != true)
        #expect(composer() === originalEditor)
        #expect(window.firstResponder === originalEditor)

        state.draftText = ""
        try await settleLayout(in: host, description: "cleared draft keeps composer identity") {
            originalEditor.string.isEmpty
        }
        #expect(composer() === originalEditor)
        #expect(window.firstResponder === originalEditor)
        #expect(!window.isVisible)
    }

    @Test func slashCompletionReopensAfterEscapeAndClearingDraft() async throws {
        let registry = SessionRegistry { _, _ in
            Issue.record("Completion test started Pi")
            throw CancellationError()
        }
        let state = WindowState(preferences: .init(showConversations: false, showSessionInfo: false),
                                preferencesStore: nil, sessionRegistry: registry, libraryEnvironment: [:])
        let host = NSHostingView(rootView: ConversationWorkspaceView(windowState: state))
        let window = offscreenWindow(host, size: NSSize(width: 900, height: 700))
        defer { window.contentView = nil }

        func composer() -> NSTextView? {
            descendants(of: host).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Message composer" }
        }

        try await settleLayout(in: host, description: "empty composer ready") { composer() != nil }
        let editor = try #require(composer())

        state.draftText = "/"
        try await settleLayout(in: host, description: "slash draft mounts completion") {
            editor.string == "/"
                && editor.delegate?.textView?(editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))) == true
        }
        #expect(editor.delegate?.textView?(editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))) == false)

        state.draftText = ""
        try await settleLayout(in: host, description: "cleared draft settles layout") {
            editor.string.isEmpty
        }

        state.draftText = "/"
        try await settleLayout(in: host, description: "retyped slash reopens completion") {
            editor.string == "/"
                && editor.delegate?.textView?(editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))) == true
        }
        #expect(!window.isVisible)
    }

    @Test func emptyDraftStarterMountsCompletionAndAcceptsHighlightedOption() async throws {
        let registry = SessionRegistry { _, _ in
            Issue.record("Empty starter started Pi")
            throw CancellationError()
        }
        let state = WindowState(preferences: .init(showSessionInfo: false), preferencesStore: nil,
                                sessionRegistry: registry, libraryEnvironment: [:])
        state.selectProjectFolder(FileManager.default.temporaryDirectory)
        let interaction = OffscreenCompletion(state: state)
        let host = NSHostingView(rootView: OffscreenCompletionHost(interaction: interaction))
        let window = offscreenWindow(host, size: NSSize(width: 720, height: 400))
        defer { window.contentView = nil }

        #expect(state.draftText.isEmpty)
        interaction.starterRequest = ComposerStarterRequest(starter: .commands, draftHandle: state.activeDraftHandle)
        try await settleLayout(in: host, description: "empty draft starter mounts completion") {
            interaction.popovers.handle(.moveDown)
        }
        #expect(state.draftText == "/")
        #expect(interaction.cursorOffset == 1)
        #expect(interaction.popovers.handle(.moveDown))
        #expect(interaction.popovers.handle(.moveDown))
        #expect(interaction.popovers.handle(.accept))
        try await settleLayout(in: host, description: "/session opens Session Info") { state.contextFocusRequest == 1 }
        #expect(state.draftText.isEmpty)
        #expect(!window.isVisible)
    }

    private func offscreenWindow(_ host: NSView, size: NSSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = host
        render(host)
        return window
    }

    private func settleLayout(in host: NSView, description: String = "edit detail", until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            render(host)
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        let scrollViews = descendants(of: host).compactMap { $0 as? NSScrollView }.map {
            "\($0.bounds.size)/\($0.documentVisibleRect), vertical scroller: \($0.verticalScroller != nil)"
        }
        let textFrames = accessibilityElements(in: host).compactMap { element -> String? in
            guard let value = element.accessibilityValue() as? String else { return nil }
            return "\(value): \(element.accessibilityFrame())"
        }
        let detail = "\(description): host \(host.bounds), scroll views \(scrollViews), text \(textFrames)"
        try #require(ready(), Comment(rawValue: detail))
    }

    private func render(_ host: NSView) {
        host.superview?.layoutSubtreeIfNeeded()
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    private func splitView(in host: NSView) -> NSSplitView? {
        descendants(of: host).compactMap { $0 as? NSSplitView }.first
    }

    private func hasSidebarFilter(in host: NSView) -> Bool {
        descendants(of: host).contains { ($0 as? NSTextField)?.placeholderString == "Filter…" }
    }

    private func hasInspectorView(in host: NSView, width: Double) -> Bool {
        descendants(of: host).compactMap { $0 as? NSScrollView }.contains { scroll in
            abs(Double(scroll.bounds.width) - width) < 1 && scroll.verticalScroller != nil
        }
    }

    private func selectableText(in host: NSView) -> [String] {
        accessibilityElements(in: host).compactMap { $0.accessibilityValue() as? String }
    }

    private func accessibilityElements(in root: NSAccessibilityProtocol) -> [NSAccessibilityProtocol] {
        var pending = [root]
        var seen = Set<ObjectIdentifier>()
        var elements: [NSAccessibilityProtocol] = []
        while let element = pending.popLast() {
            guard seen.insert(ObjectIdentifier(element)).inserted else { continue }
            elements.append(element)
            let children = element.accessibilityChildren() ?? []
            pending += children.compactMap { $0 as? NSAccessibilityProtocol }
            if let view = element as? NSView {
                pending += view.subviews
            }
        }
        return elements
    }
}

@MainActor
@Observable
private final class OffscreenCompletion {
    let state: WindowState
    var starterRequest: ComposerStarterRequest?
    var cursorOffset: Int?
    var ignoredCompletion: ComposerPopoversView.Completion?
    var palette: SlashCommandPalette?
    var controller: CompletionController?

    init(state: WindowState) {
        self.state = state
    }

    var popovers: ComposerPopoversView {
        @Bindable var fixture = self
        return ComposerPopoversView(window: state, session: state.session, starterRequest: starterRequest,
                                    cursorOffset: $fixture.cursorOffset, ignoredCompletion: $fixture.ignoredCompletion,
                                    palette: $fixture.palette, controller: $fixture.controller) { text, cursor in
            self.state.draftText = text
            self.cursorOffset = cursor
        }
    }
}

private struct OffscreenCompletionHost: View {
    let interaction: OffscreenCompletion

    var body: some View {
        let popovers = interaction.popovers
        popovers.updating(popovers.presentedPanel)
    }
}
