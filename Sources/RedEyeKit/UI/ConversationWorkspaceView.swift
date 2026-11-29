import AppKit
import SwiftUI

public struct ConversationWorkspaceView: View {
    @Bindable private var windowState: WindowState
    @FocusState private var findFocused: Bool
    @State private var starterRequest: ComposerStarterRequest?
    @MainActor private static var hasReportedLaunchReady = false

    public init(windowState: WindowState) {
        self.windowState = windowState
    }

    public var body: some View {
        let session = windowState.session
        VStack(spacing: 0) {
            if windowState.isTranscriptSearchPresented {
                findBar(session)
            }
            if windowState.shouldShowWorkspaceBanner {
                workspaceHeader(session)
            }
            TranscriptTimelineView(session: session, window: windowState,
                                   insertStarter: { starterRequest = ComposerStarterRequest(starter: $0) })
                .id(windowState.activeDraftHandle)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ConversationInputView(windowState: windowState, session: session, starterRequest: starterRequest) {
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
            TextField("Find in Conversation…", text: $windowState.transcriptSearchQuery)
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
            Button("Close Find", systemImage: "xmark") {
                dismissFindBar()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Close Find (Esc)")
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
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
            if let path = windowState.selectedWorkspacePath {
                Label(NSString(string: path).abbreviatingWithTildeInPath, systemImage: "folder")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .help(path)
            }

            Spacer(minLength: 8)

            if windowState.temporaryDrafts.contains(windowState.activeDraftHandle) {
                Label("Temporary", systemImage: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if windowState.hasMissingWorkspace, let file = state.sessionFile {
                Button("Choose Folder to Continue…", systemImage: "exclamationmark.triangle") {
                    windowState.forkInAnotherDirectory(file: file, locating: true)
                }
                .buttonStyle(ComposerControlStyle(foreground: RedEyeBrand.needsInput))
                .accessibilityLabel("Locate Missing Workspace…")
            } else if state.workerPhase == .starting {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(RedEyeBrand.working)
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
    let starterRequest: ComposerStarterRequest?
    let editorPresented: () -> Void
    @State private var cursorOffset: Int?
    @State private var selectionRequest: EditorSelection?
    @State private var ignoredCompletion: ComposerPopoversView.Completion?
    @State private var palette: SlashCommandPalette?
    @State private var completionController: CompletionController?
    @State private var editorHeight: CGFloat = ComposerEditorLayout.minHeight
    @State private var editorFocused = false
    @State private var renameText = ""
    @State private var isDropTarget = false
    @State private var isAttachmentMenuHovered = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let state = session.controls
        VStack(alignment: .leading, spacing: 8) {
            if let activity = ComposerActivityView(windowState: windowState, session: session, state: state,
                                                   restoreQueue: restoreQueue) {
                activity
            }
            composer(state)
            if !state.widgetsBelow.isEmpty {
                ComposerWidgetsView(widgets: state.widgetsBelow)
            }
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
        .frame(maxWidth: 760)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .task(id: state.workingDirectory) { await session.refreshOfflineOptions() }
        .alert("Rename Conversation", isPresented: $windowState.composerRenamePresented) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                Task {
                    await windowState.runComposerAction(on: session) {
                        if session.controls.workerPhase == .dormant {
                            await session.ensureResumedForLiveAction()
                        }
                        try await session.renameSession(name)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: windowState.composerRenamePresented) {
            if windowState.composerRenamePresented { renameText = session.controls.sessionName ?? "" }
        }
    }

    private func restoreQueue() {
        windowState.resolveRecoveredQueue(restore: true)
        let offset = session.draftText.utf16.count
        selectionRequest = EditorSelection(offset: offset)
        cursorOffset = offset
    }

    private func composer(_ state: SessionControls) -> some View {
        let outline = editorFocused || isDropTarget ? RedEyeBrand.accent.opacity(0.45) : RedEyeBrand.hairline
        let popovers = ComposerPopoversView(window: windowState, session: session, starterRequest: starterRequest,
                                            cursorOffset: $cursorOffset, ignoredCompletion: $ignoredCompletion,
                                            palette: $palette, controller: $completionController, replaceDraft: replaceDraft)
        return VStack(alignment: .leading, spacing: 8) {
            ComposerEditor(
                text: $windowState.draftText,
                placeholder: composerPlaceholder(state),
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
                completionKey: popovers.handle,
                dismissCompletion: popovers.dismissCompletion
            )
            .focusSection()
            .frame(height: editorHeight)
            .modifier(popovers)
            attachmentChips
            composerFooter(state)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RedEyeBrand.subtleSurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(outline, lineWidth: 1 / displayScale)
                .allowsHitTesting(false)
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

    private func composerPlaceholder(_ state: SessionControls) -> String {
        if let directory = state.workingDirectory { return "Ask about \(directory.lastPathComponent)…" }
        return "Choose a folder or start typing…"
    }

    private func composerFooter(_ state: SessionControls) -> some View {
        let shell = state.draftText.hasPrefix("!")
        let showsThinking = state.workerPhase != .ready || session.selectedModel?["reasoning"]?.boolValue != false
        let usage = session.contextUsage
        return HStack(spacing: 4) {
            attachmentMenu
            modelPicker(showsThinking: showsThinking)
            if showsThinking {
                thinkingPicker
                    .fixedSize(horizontal: true, vertical: false)
            }
            Spacer(minLength: 4)
            if usage.hasUsageMetrics {
                ContextRing(snapshot: usage) { windowState.showSessionInfo(atContext: true) }
            }
            if state.directShellCommandId != nil {
                Button { session.stopDirectShell() } label: {
                    Text("Stop Shell").padding(.horizontal, 10)
                }
                .buttonStyle(ComposerSendStyle())
                .help("Stop Shell Command")
            } else {
                if session.isRunActive && !shell {
                    Button("Steer") { windowState.routeComposerSubmission(steering: true, palette: palette) }
                        .buttonStyle(ComposerSendStyle(prominent: false))
                        .disabled(!windowState.canSendComposer)
                        .help("Guide the current response after its active step")
                }
                sendButton(shell: shell)
            }
        }
    }

    private func sendButton(shell: Bool) -> some View {
        Button {
            windowState.routeComposerSubmission(steering: false, palette: palette)
        } label: {
            if shell {
                Text("Run Shell").padding(.horizontal, 10)
            } else if session.isRunActive {
                Text("Send Next").padding(.horizontal, 10)
            } else {
                Label("Send", systemImage: "arrow.up")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 13, weight: .semibold))
            }
        }
        .buttonStyle(ComposerSendStyle())
        .disabled(!windowState.canSendComposer)
        .help(primaryTitle(shell: shell))
    }

    private var attachmentMenu: some View {
        Menu {
            Button("Attach File…") {
                let urls = windowState.chooseComposerFiles(insertPaths: false)
                Task { await windowState.attachComposerFiles(urls, to: session) }
            }
            Button("Insert Path…") { insertPaths() }
            Button("Paste Image") { windowState.pasteComposerImage() }
        } label: {
            Label("Attach", systemImage: "paperclip")
                .labelStyle(.iconOnly)
                .frame(width: RedEyeMetrics.controlHeight, height: RedEyeMetrics.controlHeight)
                .contentShape(Rectangle())
                .modifier(NeutralIconForeground())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .background(isAttachmentMenuHovered ? RedEyeBrand.subtleSurface : .clear,
                    in: RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius))
        .onHover { isAttachmentMenuHovered = $0 }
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
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func modelPicker(showsThinking: Bool) -> some View {
        let selected = session.presentedModelLabel
        let answeringLabel: String
        if let answering = session.answeringModel, answering != session.selectedModelLabel {
            answeringLabel = "Answering: \(answering)"
        } else {
            answeringLabel = ""
        }
        return Button { windowState.composerPicker = .model } label: {
            Label(selected, systemImage: "cpu")
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .buttonStyle(ComposerControlStyle())
        .disabled(!session.canChooseModelAndThinking)
        .help(answeringLabel.isEmpty ? "Model: \(selected)" : "Model: \(selected)\n\(answeringLabel)")
        .accessibilityLabel("Model: \(selected)")
        .accessibilityValue(answeringLabel)
        .popover(item: pickerBinding(for: showsThinking ? [.model] : [.model, .thinking])) { picker in
            ComposerPickerPanel(picker: picker, session: session)
        }
    }

    private var thinkingPicker: some View {
        let level = session.presentedThinkingLevel.rawValue.capitalized
        return Button { windowState.composerPicker = .thinking } label: {
            Label(level, systemImage: "brain").lineLimit(1).font(.caption)
        }
        .buttonStyle(ComposerControlStyle())
        .disabled(!session.canChooseModelAndThinking)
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

    private func primaryTitle(shell: Bool) -> String {
        if shell { return "Run Shell Command" }
        return session.isRunActive ? "Send after current response finishes" : "Send"
    }
}

private struct ComposerSendStyle: ButtonStyle {
    var prominent = true
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule()
        let highlighted = hovering || configuration.isPressed
        return configuration.label
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, prominent ? 0 : 8)
            .frame(minWidth: RedEyeMetrics.sendCircle)
            .frame(height: RedEyeMetrics.sendCircle)
            .foregroundStyle(prominent ? .white : RedEyeBrand.accent)
            .background(background(highlighted: highlighted), in: shape)
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 }
    }

    private func background(highlighted: Bool) -> Color {
        if prominent { return RedEyeBrand.accent.opacity(highlighted ? 0.85 : 1) }
        return highlighted ? RedEyeBrand.accent.opacity(0.08) : .clear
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
    let placeholder: String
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
        let editor = ComposerTextView(usingTextLayoutManager: true)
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
        editor.font = .systemFont(ofSize: 14)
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
        if editor.placeholder != placeholder {
            editor.placeholder = placeholder
            editor.setAccessibilityHelp(placeholder)
            editor.needsDisplay = true
        }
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
                guard let self, let editor else { return }
                let verticalInset = editor.textContainerInset.height * 2
                let limit = ComposerEditorLayout.maxHeight - verticalInset
                guard let textHeight = measuredTextHeight(for: editor, limit: limit) else { return }
                parent.heightChanged(ComposerEditorLayout.clampedHeight(
                    measuredTextHeight: textHeight,
                    verticalInset: verticalInset
                ))
            }
        }

        @MainActor
        private func measuredTextHeight(for editor: NSTextView, limit: CGFloat) -> CGFloat? {
            guard let container = editor.textContainer, container.size.width > 0 else { return nil }
            if let manager = editor.textLayoutManager {
                var height: CGFloat = 0
                manager.enumerateTextLayoutFragments(from: nil, options: [.ensuresLayout, .ensuresExtraLineFragment]) {
                    height = max(height, $0.layoutFragmentFrame.maxY)
                    return height < limit
                }
                return height
            }

            guard let manager = editor.layoutManager else { return nil }
            let bounds = CGRect(x: 0, y: 0, width: container.size.width, height: limit)
            manager.ensureLayout(forBoundingRect: bounds, in: container)
            return manager.usedRect(for: container).height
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
    var placeholder = ""
    var pasteImage: (() -> Bool)?
    var focusChanged: ((Bool) -> Void)?
    var boundsChanged: (() -> Void)?
    private var lastLayoutWidth: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), let font, let textContainer else { return }
        var origin = textContainerOrigin
        origin.x += textContainer.lineFragmentPadding
        (placeholder as NSString).draw(at: origin, withAttributes: [
            .font: font,
            .foregroundColor: NSColor.placeholderTextColor
        ])
    }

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
