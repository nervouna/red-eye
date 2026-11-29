import AppKit
import SwiftUI

public struct ConversationWorkspaceView: View {
    @Bindable private var windowState: WindowState
    @FocusState private var findFocused: Bool
    @MainActor private static var hasReportedLaunchReady = false

    public init(windowState: WindowState) {
        self.windowState = windowState
    }

    public var body: some View {
        let session = windowState.session
        VStack(spacing: 0) {
            if windowState.isTranscriptSearchPresented {
                findBar(session)
                Divider()
            }
            if windowState.shouldShowWorkspaceBanner {
                workspaceHeader(session)
                Divider()
            }
            TranscriptTimelineView(session: session, query: windowState.transcriptSearchQuery,
                                   restoredOffset: windowState.transcriptAnchors[session.librarySummary.handle],
                                   showThinking: windowState.showThinking, toolExpansion: windowState.toolExpansion,
                                   navigation: windowState.transcriptNavigation, selection: $windowState.transcriptSelection,
                                   inspect: { windowState.presentation = .transcriptOutput }) {
                windowState.transcriptAnchors[session.librarySummary.handle] = $0
            }
                .id(windowState.activeDraftHandle)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ConversationInputView(windowState: windowState, session: session) {
                reportLaunchReadyIfNeeded()
                windowState.composerDidPresent()
            }
            .id(windowState.activeDraftHandle)
            .task(id: ContextRefreshKey(session)) { await windowState.refreshSmallContext(for: session) }
        }
        .frame(minWidth: WindowLayoutPolicy.minimumCenterWidth, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func findBar(_ session: SessionCoordinator) -> some View {
        let query = windowState.transcriptSearchQuery
        let matchCount = query.isEmpty ? 0 : session.transcript.matchCount(for: query)
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in conversation...", text: $windowState.transcriptSearchQuery)
                .focused($findFocused)
                .onChange(of: windowState.findRequest, initial: true) { findFocused = true }
                .onSubmit {
                    if matchCount > 0 {
                        windowState.navigateTranscript(.nextMatch)
                    }
                }
                .textFieldStyle(.plain)
                .accessibilityLabel("Find in conversation")
            if !query.isEmpty {
                Text(matchCount == 1 ? "1 match" : "\(matchCount) matches")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Button("Previous Match", systemImage: "chevron.up") {
                windowState.navigateTranscript(.previousMatch)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(matchCount == 0)
            .help("Previous Match")
            Button("Next Match", systemImage: "chevron.down") {
                windowState.navigateTranscript(.nextMatch)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(matchCount == 0)
            .help("Next Match")
            Button("Done") {
                dismissFindBar()
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .onExitCommand {
            dismissFindBar()
        }
    }

    private func dismissFindBar() {
        windowState.isTranscriptSearchPresented = false
        windowState.transcriptSearchQuery = ""
        windowState.focusComposer()
    }

    private func workspaceHeader(_ session: SessionCoordinator) -> some View {
        let state = session.controls
        return HStack(spacing: 8) {
            if windowState.canChooseWorkspace && windowState.selectedWorkspacePath == nil {
                Button {
                    windowState.chooseWorkspace()
                } label: {
                    Label("Choose Workspace…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.link)
                .accessibilityLabel("Choose Workspace")
                .disabled(state.workerPhase == .starting || state.workerPhase == .stopping)
            } else if let path = windowState.selectedWorkspacePath {
                Label(NSString(string: path).abbreviatingWithTildeInPath, systemImage: "folder")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .help(path)
            }

            Spacer(minLength: 8)

            if windowState.temporaryDrafts.contains(windowState.activeDraftHandle) {
                Text("Temporary")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if windowState.canResume {
                Button("Resume Conversation") {
                    windowState.resumeDisplayedConversation()
                }
                .controlSize(.small)
            } else if windowState.hasMissingWorkspace, let file = state.sessionFile {
                Button("Locate Missing Workspace…") {
                    windowState.forkInAnotherDirectory(file: file, locating: true)
                }
                .controlSize(.small)
            } else if state.workerPhase == .starting {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Starting…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Starting Pi")
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private func reportLaunchReadyIfNeeded() {
        guard !Self.hasReportedLaunchReady else { return }
        guard let readyPath = ProcessInfo.processInfo.environment["REDEYE_LAUNCH_READY_FILE"],
              !readyPath.isEmpty else { return }
        Self.hasReportedLaunchReady = true
        let timestamp = String(format: "%.6f", Date().timeIntervalSince1970)
        let url = URL(fileURLWithPath: readyPath)
        try? Data(timestamp.utf8).write(to: url, options: [.atomic])
    }
}

private struct ConversationInputView: View {
    @Bindable var windowState: WindowState
    let session: SessionCoordinator
    let editorPresented: () -> Void
    @State private var cursorOffset: Int?
    @State private var selectionRequest: EditorSelection?
    @State private var ignoredCompletion: ComposerPopoversView.Completion?
    @State private var palette: SlashCommandPalette?
    @State private var completionController = CompletionController()
    @State private var editorHeight: CGFloat = ComposerEditorLayout.minHeight
    @State private var editorFocused = false
    @State private var renameText = ""
    @State private var isDropTarget = false

    var body: some View {
        let state = session.controls
        VStack(alignment: .leading, spacing: 8) {
            if let error = errorMessage(state) {
                HStack(alignment: .top) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                    Spacer(minLength: 4)
                    if state.workerPhase == .ready || state.workerPhase == .starting {
                        Button("Disconnect Pi") { Task { await session.shutdown() } }
                    } else if case .failed = state.workerPhase, state.sessionFile == nil {
                        Button("Choose Pi…") { windowState.choosePiExecutable() }
                    }
                    Button("Dismiss", systemImage: "xmark") { session.dismissError() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            deliveryStrip(state)
            let notices = Array(state.notices.suffix(3))
            ForEach(notices) { notice in
                Label(notice.message, systemImage: noticeIcon(notice.notifyType))
                    .font(.callout)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(noticeColor(notice.notifyType).opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(noticeColor(notice.notifyType))
            }
            composerFeedback
            widgets(state.widgetsAbove)
            if let dialog = state.blockingDialogs.first {
                ExtensionDialogCardView(dialog: dialog, remaining: state.blockingDialogs.count - 1, focusRequest: windowState.requestFocusRevision) { answer in
                    session.answerDialog(dialog.id, response: answer)
                } cancel: {
                    session.cancelDialog(dialog.id)
                }
                .id(dialog.id)
            }
            composer(state)
            widgets(state.widgetsBelow)
            if !state.statuses.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(state.statuses.keys.sorted(), id: \.self) { key in
                            Text(verbatim: state.statuses[key] ?? "").font(.caption)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .alert("Rename Conversation", isPresented: $windowState.composerRenamePresented) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                Task { await windowState.runComposerAction(on: session) { try await session.renameSession(name) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: windowState.composerRenamePresented) {
            if windowState.composerRenamePresented { renameText = session.controls.sessionName ?? "" }
        }
    }

    @ViewBuilder private var composerFeedback: some View {
        if let error = windowState.composerError {
            HStack {
                Label(error, systemImage: "info.circle").foregroundStyle(.secondary)
                Spacer()
                Button("Dismiss") { windowState.composerError = nil }
            }
        }
        if let handoff = windowState.terminalHandoff {
            HStack {
                Label(handoff, systemImage: "terminal")
                Spacer()
                Button("Dismiss") { windowState.terminalHandoff = nil }
            }
        }
        if let pending = windowState.concurrentSubmission, pending.handle == session.librarySummary.handle {
            VStack(alignment: .leading, spacing: 6) {
                Label("Another run is active in \(pending.directory.path). Both runs can change the same files.",
                      systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                HStack {
                    Button("Cancel") { windowState.concurrentSubmission = nil }
                    Button("Run Anyway") { windowState.confirmConcurrentSubmission(pending) }
                }
            }
            .padding(6)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func noticeIcon(_ severity: ExtensionUINotifyType?) -> String {
        switch severity {
        case .some(.warning): "exclamationmark.triangle"
        case .some(.error): "xmark.octagon"
        default: "info.circle"
        }
    }

    private func noticeColor(_ severity: ExtensionUINotifyType?) -> Color {
        switch severity {
        case .some(.warning): .orange
        case .some(.error): .red
        default: .secondary
        }
    }

    @ViewBuilder private func deliveryStrip(_ state: SessionControls) -> some View {
        if case .sending = state.submission {
            Label("Sending…", systemImage: "arrow.up.circle").font(.caption)
        }
        if state.isReconcilingHistory {
            Label("Reading Conversation…", systemImage: "clock").font(.caption)
        }
        queue("Steering", state.queue.steering)
        queue("After Run", state.queue.followUp)
        queue("Recovered Queue (Not Sent)", state.queue.recoveredQueueText)
        if let prefill = state.pendingPrefill {
            HStack {
                Text(verbatim: prefill).lineLimit(2)
                Spacer()
                Button("Insert") { session.acceptPrefill(true) }
                Button("Replace") { session.replaceWithPrefill() }
                Button("Dismiss") { session.acceptPrefill(false) }
            }
            .font(.caption)
        }
    }

    @ViewBuilder private func queue(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            DisclosureGroup("\(title) (\(items.count))") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(items.indices, id: \.self) { index in
                            Text(verbatim: items[index]).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 90)
            }
            .font(.caption)
        }
    }

    private func composer(_ state: SessionControls) -> some View {
        let shell = state.draftText.hasPrefix("!")
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                ComposerEditor(
                    text: $windowState.draftText,
                    focusRequest: windowState.focusTarget == .composer ? windowState.focusRequestCounter : nil,
                    selectionRequest: selectionRequest,
                    cursorChanged: { cursorOffset = $0 },
                    heightChanged: { newHeight in
                        if abs(editorHeight - newHeight) > 0.5 {
                            editorHeight = newHeight
                        }
                    },
                    focusChanged: { editorFocused = $0 },
                    editorPresented: editorPresented,
                    submit: { windowState.routeComposerSubmission(steering: false, palette: palette) },
                    pasteImage: { windowState.pasteComposerImage(onlyIfImage: true) },
                    completionKey: { completionController.handle($0) },
                    dismissCompletion: dismissCompletion
                )
                .focusSection()
                if state.draftText.isEmpty {
                    Text("Message Pi…")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: editorHeight)
            .modifier(ComposerPopoversView(window: windowState, session: session, cursorOffset: cursorOffset,
                                           ignoredCompletion: $ignoredCompletion, palette: $palette,
                                           controller: completionController, replaceDraft: replaceDraft))
            attachmentChips
            HStack(spacing: 6) {
                attachmentMenu
                ContextRing(snapshot: session.contextUsage) { windowState.showSessionInfo(atContext: true) }
                modelPicker
                thinkingPicker(state)
                Spacer(minLength: 0)
                if state.directShellCommandId != nil {
                    Button("Stop Shell Command") { session.stopDirectShell() }
                } else {
                    if session.isRunActive && !shell {
                        Button("Steer Next Turn") { windowState.routeComposerSubmission(steering: true, palette: palette) }
                            .disabled(!windowState.canSendComposer)
                    }
                    Button(primaryTitle(shell: shell)) { windowState.routeComposerSubmission(steering: false, palette: palette) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(!windowState.canSendComposer)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 12)
                .fill(.quaternary.opacity(0.22))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(editorFocused ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.22), lineWidth: 1)
        }
        .background {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.1))
            }
        }
        .onChange(of: windowState.insertPathRequest) { insertPaths() }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            Task { await windowState.attachComposerFiles(urls, to: session) }
            return true
        } isTargeted: {
            isDropTarget = $0
        }
    }

    private var attachmentMenu: some View {
        Menu("Attachments", systemImage: "paperclip") {
            Button("Attach File…") {
                let urls = windowState.chooseComposerFiles(insertPaths: false)
                Task { await windowState.attachComposerFiles(urls, to: session) }
            }
            Button("Insert Path…") { insertPaths() }
            Button("Paste Image") { windowState.pasteComposerImage() }
        }
        .menuStyle(.borderlessButton)
        .labelStyle(.iconOnly)
        .fixedSize()
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.45), in: Capsule())
        .help("Attach or drop files, insert a path, or paste an image")
    }

    @ViewBuilder private var attachmentChips: some View {
        if !session.attachments.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(session.attachments) { attachment in
                        HStack(spacing: 4) {
                            Text(attachment.displayName).lineLimit(1)
                            Button("Remove \(attachment.displayName)", systemImage: "xmark.circle.fill") {
                                session.removeAttachment(attachment.id)
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                        }
                        .font(.caption)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private var modelPicker: some View {
        let selected = session.selectedModelLabel ?? "Pi default"
        let answering = session.answeringModel
        return Button { windowState.composerPicker = .model } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(selected).lineLimit(1).truncationMode(.middle)
                if let answering, answering != selected {
                    Text("Answering: \(answering)").lineLimit(1).foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        }
        .buttonStyle(ComposerControlCapsuleStyle())
        .accessibilityLabel("Model: \(selected)")
        .accessibilityValue(answering == selected ? "" : answering.map { "Answering: \($0)" } ?? "")
        .popover(item: pickerBinding(for: [.model])) { picker in
            ComposerPickerPanel(picker: picker, session: session)
        }
    }

    private func thinkingPicker(_ state: SessionControls) -> some View {
        let level = state.workerPhase == .ready ? (state.thinkingLevel?.rawValue ?? "Pi default") : "Pi default"
        return Button { windowState.composerPicker = .thinking } label: {
            Label(level, systemImage: "brain").lineLimit(1).font(.caption)
        }
        .buttonStyle(ComposerControlCapsuleStyle())
        .accessibilityLabel("Thinking: \(level)")
        .popover(item: pickerBinding(for: [.thinking])) { picker in
            ComposerPickerPanel(picker: picker, session: session)
        }
    }

    private func pickerBinding(for allowed: Set<ComposerPicker>) -> Binding<ComposerPicker?> {
        Binding {
            guard let picker = windowState.composerPicker, allowed.contains(picker) else { return nil }
            return picker
        } set: { new in
            if let new { windowState.composerPicker = new }
            else if let old = windowState.composerPicker, allowed.contains(old) { windowState.composerPicker = nil }
        }
    }

    private func insertPaths() {
        let paths = windowState.chooseComposerFiles(insertPaths: true).map(\.path)
        guard !paths.isEmpty else { return }
        let text = session.draftText
        let offset = min(cursorOffset ?? text.utf16.count, text.utf16.count)
        let caret = Range(NSRange(location: offset, length: 0), in: text)?.lowerBound ?? text.endIndex
        let prependSpace = text[..<caret].last?.isWhitespace == false
        let insertion = (prependSpace ? " " : "") + paths.joined(separator: " ") + " "
        let updated = String(text[..<caret]) + insertion + text[caret...]
        replaceDraft(updated, cursor: caret.utf16Offset(in: text) + insertion.utf16.count)
    }

    private func replaceDraft(_ text: String, cursor: Int) {
        windowState.draftText = text
        selectionRequest = EditorSelection(offset: cursor)
        cursorOffset = cursor
        windowState.focusComposer()
    }

    private func dismissCompletion() -> Bool {
        guard let completion = ComposerPopoversView.Completion.active(in: session.draftText, cursorOffset: cursorOffset,
                                                                       directory: session.librarySummary.directory),
              completion != ignoredCompletion else { return false }
        ignoredCompletion = completion
        return true
    }

    private func primaryTitle(shell: Bool) -> String {
        if shell { return "Run Shell Command" }
        return session.isRunActive ? "Queue after Run" : "Send"
    }

    @ViewBuilder private func widgets(_ widgets: [String: [String]]) -> some View {
        ForEach(widgets.keys.sorted(), id: \.self) { key in
            Text(verbatim: widgets[key, default: []].joined(separator: "\n")).font(.caption.monospaced())
        }
    }

    private func errorMessage(_ state: SessionControls) -> String? {
        switch state.submission {
        case let .unknownOutcome(reason):
            return "Unknown outcome. \(reason) The draft was not automatically resent."
        case let .rejected(message):
            if message.localizedCaseInsensitiveContains("no model") || message.localizedCaseInsensitiveContains("api key") {
                return "\(message) Configure a model and provider in Pi in Terminal, then try again."
            }
            return message
        default:
            return state.lastError
        }
    }
}

private struct ComposerControlCapsuleStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(
                    configuration.isPressed
                        ? Color.secondary.opacity(0.22)
                        : (hovering ? Color.secondary.opacity(0.14) : Color.secondary.opacity(0.08))
                )
            )
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}

enum ComposerEditorLayout {
    static let minHeight: CGFloat = 44
    static let maxHeight: CGFloat = 180

    static func clampedHeight(measuredTextHeight: CGFloat, verticalInset: CGFloat = 12) -> CGFloat {
        let total = measuredTextHeight + verticalInset
        return min(maxHeight, max(minHeight, ceil(total)))
    }
}

private struct EditorSelection: Equatable {
    let id = UUID()
    let offset: Int
}

private struct ComposerEditor: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: Int?
    let selectionRequest: EditorSelection?
    let cursorChanged: (Int) -> Void
    let heightChanged: (CGFloat) -> Void
    let focusChanged: (Bool) -> Void
    let editorPresented: () -> Void
    let submit: () -> Void
    let pasteImage: () -> Bool
    let completionKey: (CompletionKeyAction) -> Bool
    let dismissCompletion: () -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let editor = ComposerTextView(frame: scroll.contentView.bounds)
        editor.delegate = context.coordinator
        editor.pasteImage = { [weak coordinator = context.coordinator] in coordinator?.parent.pasteImage() ?? false }
        editor.focusChanged = { [weak coordinator = context.coordinator] focused in
            coordinator?.parent.focusChanged(focused)
        }
        editor.boundsChanged = { [weak coordinator = context.coordinator, weak editor] in
            guard let coordinator, let editor else { return }
            coordinator.scheduleHeightUpdate(for: editor)
        }
        editor.isRichText = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.allowsUndo = true
        editor.font = .systemFont(ofSize: NSFont.systemFontSize)
        editor.drawsBackground = false
        editor.textContainerInset = NSSize(width: 2, height: 6)
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.minSize = NSSize(width: 0, height: ComposerEditorLayout.minHeight)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel("Message composer")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? ComposerTextView else { return }
        let coordinator = context.coordinator
        coordinator.parent = self
        if editor.string != text, !editor.hasMarkedText() {
            editor.string = text
            coordinator.scheduleHeightUpdate(for: editor)
        }
        if let focusRequest, coordinator.lastFocusRequest != focusRequest {
            coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { [weak editor, weak coordinator] in
                guard let coordinator, coordinator.parent.focusRequest == focusRequest, let editor,
                      let window = editor.window, window.isVisible else { return }
                guard window.makeFirstResponder(editor), window.firstResponder === editor else { return }
                coordinator.parent.editorPresented()
            }
        }
        if let selectionRequest, selectionRequest != coordinator.lastSelectionRequest {
            coordinator.lastSelectionRequest = selectionRequest
            let offset = min(selectionRequest.offset, editor.string.utf16.count)
            editor.setSelectedRange(NSRange(location: offset, length: 0))
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerEditor
        var lastFocusRequest: Int?
        var lastSelectionRequest: EditorSelection?

        init(_ parent: ComposerEditor) { self.parent = parent }

        @MainActor
        func scheduleHeightUpdate(for editor: NSTextView) {
            Task { @MainActor [weak self, weak editor] in
                guard let self, let editor,
                      let layoutManager = editor.layoutManager,
                      let textContainer = editor.textContainer else { return }
                layoutManager.ensureLayout(for: textContainer)
                let usedRect = layoutManager.usedRect(for: textContainer)
                let height = ComposerEditorLayout.clampedHeight(
                    measuredTextHeight: usedRect.height,
                    verticalInset: editor.textContainerInset.height * 2
                )
                parent.heightChanged(height)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? ComposerTextView else { return }
            scheduleHeightUpdate(for: editor)
            guard !editor.hasMarkedText() else { return }
            parent.text = editor.string
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let editor = notification.object as? ComposerTextView else { return }
            DispatchQueue.main.async { [weak self, weak editor] in
                guard let self, let editor, !editor.hasMarkedText() else { return }
                parent.cursorChanged(editor.selectedRange().location)
            }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)), !textView.hasMarkedText() {
                return parent.dismissCompletion()
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)), !textView.hasMarkedText() {
                return parent.completionKey(.moveUp)
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)), !textView.hasMarkedText() {
                return parent.completionKey(.moveDown)
            }
            if commandSelector == #selector(NSResponder.insertTab(_:)), !textView.hasMarkedText() {
                return parent.completionKey(.accept)
            }
            guard commandSelector == #selector(NSResponder.insertNewline(_:)),
                  let editor = textView as? ComposerTextView, !editor.receivesCompositionReturn,
                  !editor.hasMarkedText() else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return false }
            if parent.completionKey(.accept) { return true }
            if parent.text != editor.string { parent.text = editor.string }
            parent.submit()
            return true
        }
    }
}

private final class ComposerTextView: NSTextView {
    private(set) var receivesCompositionReturn = false
    var pasteImage: (() -> Bool)?
    var focusChanged: ((Bool) -> Void)?
    var boundsChanged: (() -> Void)?
    private var lastLayoutWidth: CGFloat = 0

    override func paste(_ sender: Any?) {
        if NSPasteboard.general.string(forType: .string) == nil, pasteImage?() == true { return }
        super.paste(sender)
    }

    override func keyDown(with event: NSEvent) {
        receivesCompositionReturn = hasMarkedText()
        defer { receivesCompositionReturn = false }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { focusChanged?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { focusChanged?(false) }
        return resigned
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = newSize.width
            boundsChanged?()
        }
    }
}
