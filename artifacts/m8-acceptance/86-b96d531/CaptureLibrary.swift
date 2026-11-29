import AppKit
import SwiftUI
@testable import RedEyeKit

@main
@MainActor
struct LibraryProbe {
    static func descendants(_ v: NSView) -> [NSView] {
        v.subviews + v.subviews.flatMap(descendants)
    }
    static func capture(_ stage: String, in host: NSView, until ready: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(4)
        repeat {
            try await Task.sleep(for: .milliseconds(25))
            host.superview?.layoutSubtreeIfNeeded()
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            if ready() {
                let rect = host.bounds
                let rep = host.bitmapImageRepForCachingDisplay(in: rect)!
                host.cacheDisplay(in: rect, to: rep)
                let dir = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
                try rep.representation(using: .png, properties: [:])!.write(to: dir.appending(path: stage + ".png"))
                print(stage)
                return
            }
        } while ContinuousClock.now < end
        throw NSError(domain: stage, code: 1)
    }
    static func main() async {
        do { try await perform() } catch { print(error.localizedDescription); exit(1) }
    }
    static func perform() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        let state = WindowState(draftText: "", preferencesStore: nil, sessionRegistry: SessionRegistry { _, _ in
            preconditionFailure("Passive filtering started Pi")
        }, libraryEnvironment: [:])
        state.libraryDiscoveryComplete = true
        let host = NSHostingView(rootView: ConversationsSidebarView(windowState: state))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 640),
                           styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        win.titleVisibility = .hidden
        win.contentView = host
        win.setContentSize(NSSize(width: 300, height: 640))
        defer { win.contentView = nil }
        try await capture("01-empty", in: host) { state.libraryDiscoveryComplete && !descendants(host).contains(where: { $0 is NSScrollView }) }
        guard let field = descendants(host).compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable }) else { throw CancellationError() }
        func typeQuery(_ query: String) throws {
            guard win.makeFirstResponder(field), let editor = win.firstResponder as? NSTextView else { throw CancellationError() }
            editor.insertText(query, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        for name in ["Field notes", "Route planner"] {
            let file = URL(filePath: NSTemporaryDirectory()).appending(path: name + ".jsonl")
            state.discoveredRows[file.path] = LibraryConversationRow(identity: .saved(profileRoot: file.deletingLastPathComponent().path, canonicalFilePath: file.path),
                sessionFile: file, title: name, status: .saved, lastUpdated: Date())
        }
        try await capture("02-populated", in: host) { descendants(host).contains(where: { $0 is NSScrollView }) }
        try typeQuery("absentzz")
        try await capture("03-no-matches", in: host) { state.conversationsSearchQuery == "absentzz" && state.librarySections.isEmpty }
        precondition(state.conversationsSearchQuery == "absentzz")
        try typeQuery("planner")
        try await capture("04-one-match", in: host) { state.conversationsSearchQuery == "planner" && state.librarySections.flatMap(\.rows).map(\.title) == ["Route planner"] }
        try typeQuery("")
        try await capture("05-cleared", in: host) { state.conversationsSearchQuery.isEmpty && descendants(host).contains(where: { $0 is NSScrollView }) }
        precondition(descendants(host).contains(where: { $0 === field }))
        precondition(!win.isVisible && app.keyWindow == nil && state.session.controls.workerPhase == .dormant)
    }
}
