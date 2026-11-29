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

        let collapsedText = selectableText(in: host)
        #expect(!collapsedText.contains(oldText))
        #expect(!collapsedText.contains(newText))
        reading.setToolsExpanded(true)
        try await settleLayout(in: host) { selectableText(in: host).contains("Updated Sources/Summary.swift.") }

        let expandedText = selectableText(in: host)
        #expect(expandedText.contains(oldText))
        #expect(expandedText.contains(newText))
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
        {"type":"message","id":"a","parentId":"u","message":{"role":"assistant","content":"Start with the location.\\n\\n| Field | Example |\\n| --- | --- |\\n| Location | North trail |\\n\\n```swift\\nlet title = \\"North trail\\"\\n```"}}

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

        func verifySplitFits(width: CGFloat, paneCount: Int) async throws {
            window.setContentSize(NSSize(width: width, height: 660))
            try await settleLayout(in: host, description: "\(width) pt, \(paneCount) panes") {
                state.windowWidth == width && splitView(in: host)?.arrangedSubviews.count == paneCount
            }
            let split = try #require(splitView(in: host))
            #expect(host.convert(split.bounds, from: split).maxX <= host.bounds.maxX)
            let editor = try #require(descendants(of: host).compactMap { $0 as? NSTextView }
                .first { $0.accessibilityLabel() == "Message composer" })
            #expect(host.convert(editor.bounds, from: editor).maxX <= host.bounds.maxX)
            #expect(editor.string == "Draft to keep")
        }

        try await verifySplitFits(width: 1280, paneCount: 3)
        try await settleLayout(in: host, description: "rich transcript") {
            let transcript = selectableText(in: host)
            return transcript.contains("Example") && transcript.contains(#"let title = "North trail""#)
        }
        state.preferences.conversationsWidth = 250
        try await verifySplitFits(width: 720, paneCount: 1)
        state.toggleSessionInfo()
        #expect(state.effectiveLayout.sessionInfo == .overlay)
        try await verifySplitFits(width: 720, paneCount: 1)
        try await verifySplitFits(width: 480, paneCount: 1)
        try await verifySplitFits(width: 1280, paneCount: 3)
        #expect(state.isSelected(row))
        #expect(!window.isVisible)
    }

    @Test func nativeScrollReadingPositionSurvivesSplitChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "trail.jsonl")
        let header = try JSONEncoder().encode(["type": "session", "id": "trail", "cwd": directory.path])
        let messages = (1...45).map { index in
            """
            {"type":"message","id":"m\(index)","parentId":\(index == 1 ? "null" : "\"m\(index - 1)\""),"message":{"role":"user","content":"Trail entry \(index)"}}
            """
        }
        try (header + Data(("\n" + messages.joined(separator: "\n") + "\n").utf8)).write(to: file)
        let registry = SessionRegistry { _, _ in
            Issue.record("Offscreen preview started Pi")
            throw CancellationError()
        }
        let state = WindowState(preferences: .init(), preferencesStore: nil, sessionRegistry: registry,
                                libraryEnvironment: ["PI_CODING_AGENT_SESSION_DIR": directory.path])
        let row = LibraryConversationRow(identity: .saved(profileRoot: directory.path, canonicalFilePath: file.path),
                                         sessionFile: file, title: file.lastPathComponent, status: .saved, lastUpdated: .distantPast)
        await state.activateLibraryRow(row)
        let host = NSHostingView(rootView: RedEyeRootView(windowState: state))
        let window = offscreenWindow(host, size: NSSize(width: 1280, height: 800))
        defer { window.contentView = nil }

        func transcript() -> NSScrollView? {
            descendants(of: host).compactMap { $0 as? NSScrollView }.first {
                $0.hasVerticalScroller && $0.documentView != nil && $0.frame.width >= 480
            }
        }
        func visibleRows() -> [String] {
            guard let scroll = transcript() else { return [] }
            let clip = scroll.contentView
            let rows: [(text: String, top: CGFloat)] = descendants(of: scroll).compactMap { view in
                guard let text = view.accessibilityValue() as? String, text.hasPrefix("Trail entry ") else { return nil }
                let frame = clip.convert(view.bounds, from: view)
                guard frame.intersection(clip.bounds).height > 1 else { return nil }
                return (text, clip.isFlipped ? frame.minY : -frame.maxY)
            }
            return rows.sorted { $0.top < $1.top }.map(\.text)
        }

        try await settleLayout(in: host, description: "initial tail") { visibleRows().contains("Trail entry 45") }
        let scroll = try #require(transcript())
        let scrollbar = try #require(scroll.verticalScroller)
        scrollbar.setAccessibilityValue(NSNumber(value: 0.4))
        try await settleLayout(in: host, description: "middle rows") {
            let rows = visibleRows()
            return rows.count >= 5 && !rows.contains("Trail entry 45") && !rows.contains("Trail entry 1")
        }
        let first = try #require(visibleRows().first)

        state.toggleConversations()
        try await settleLayout(in: host, description: "sidebar hidden, top row \(first)") {
            splitView(in: host)?.arrangedSubviews.count == 1 && visibleRows().first == first
        }

        state.toggleConversations()
        try await settleLayout(in: host, description: "sidebar visible, top row \(first)") {
            splitView(in: host)?.arrangedSubviews.count == 2 && visibleRows().first == first
        }
        state.preferences.conversationsWidth = 250
        window.setContentSize(NSSize(width: 720, height: 800))
        try await settleLayout(in: host, description: "narrow split, top row \(first)") {
            state.windowWidth == 720 && visibleRows().first == first
        }
        #expect(state.isSelected(row))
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
        let detail = "\(description): host \(host.bounds), split panes \(splitView(in: host)?.arrangedSubviews.count ?? 0), text \(selectableText(in: host))"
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
