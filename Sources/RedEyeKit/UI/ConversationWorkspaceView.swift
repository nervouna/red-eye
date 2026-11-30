import AppKit
import Observation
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
            if let findBar = findBarView(session) {
                findBar
            }
            if let workspaceHeader = workspaceHeaderView(session) {
                workspaceHeader
            }
            TranscriptTimelineView(session: session, window: windowState,
                                   insertStarter: {
                                       starterRequest = ComposerStarterRequest(
                                           starter: $0,
                                           draftHandle: windowState.activeDraftHandle
                                       )
                                   })
                .id(windowState.activeDraftHandle)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ConversationInputView(windowState: windowState, session: session, starterRequest: activeStarterRequest) {
                reportLaunchReadyIfNeeded()
                windowState.composerDidPresent()
            }
            .id(windowState.activeDraftHandle)
            .task(id: GatedContextRefreshKey(presented: windowState.hasPresentedComposer, context: ContextRefreshKey(session))) {
                guard windowState.hasPresentedComposer else { return }
                await windowState.refreshSmallContext(for: session)
            }
        }
        .frame(minWidth: WindowLayoutPolicy.minimumCenterWidth, maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: windowState.activeDraftHandle) {
            starterRequest = nil
        }
    }

    private var activeStarterRequest: ComposerStarterRequest? {
        guard let starterRequest,
              starterRequest.draftHandle == nil || starterRequest.draftHandle == windowState.activeDraftHandle else {
            return nil
        }
        return starterRequest
    }

    private func findBarView(_ session: SessionCoordinator) -> AnyView? {
        guard windowState.isTranscriptSearchPresented else { return nil }
        return AnyView(findBar(session))
    }

    private func workspaceHeaderView(_ session: SessionCoordinator) -> AnyView? {
        guard windowState.shouldShowWorkspaceBanner else { return nil }
        return AnyView(workspaceHeader(session))
    }

    private struct GatedContextRefreshKey: Equatable {
        let presented: Bool
        let context: ContextRefreshKey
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
        guard let readyPath = PiSettingsStore.environmentValue(forKey: "REDEYE_LAUNCH_READY_FILE", override: nil),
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
    @State private var isBackgroundDropTarget = false
    @State private var isEditorDropTarget = false
    @State private var isAttachmentMenuHovered = false
    @State private var pickerPresentation = ComposerPickerPresentation()
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let state = session.controls
        let showsThinking = showsThinking(state)
        VStack(alignment: .leading, spacing: 8) {
            if let activity = activityView(state) {
                activity
            }
            composer(state)
            if let extras = extensionExtrasView(state) {
                extras
            }
        }
        .frame(maxWidth: 760)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .task(id: OfflineOptionsRefreshKey(presented: windowState.hasPresentedComposer, directory: state.workingDirectory)) {
            guard windowState.hasPresentedComposer else { return }
            await session.refreshOfflineOptions()
        }
        .onChange(of: windowState.composerRenamePresented) { _, presented in
            guard presented else { return }
            windowState.composerRenamePresented = false
            presentComposerRenameAlert()
        }
        .onChange(of: showsThinking, initial: true) { _, shows in
            pickerPresentation.bind(to: windowState, showsThinking: shows)
        }
        .onDisappear {
            pickerPresentation.unbind()
        }
    }

    private func showsThinking(_ state: SessionControls) -> Bool {
        state.workerPhase != .ready || session.selectedModel?["reasoning"]?.boolValue != false
    }

    private func activityView(_ state: SessionControls) -> AnyView? {
        ComposerActivityView(windowState: windowState, session: session, state: state) {
            restoreQueue()
        }.map { AnyView($0) }
    }

    private func extensionExtrasView(_ state: SessionControls) -> AnyView? {
        guard !state.widgetsBelow.isEmpty || !state.statuses.isEmpty else { return nil }
        return AnyView(
            Group {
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
        )
    }

    private func presentComposerRenameAlert() {
        let binding = windowState.bindingIdentity
        let field = NSTextField(string: session.controls.sessionName ?? "")
        field.placeholderString = "Name"
        field.frame.size.width = 280
        let alert = NSAlert()
        alert.messageText = "Rename Conversation"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,
              windowState.bindingIdentity == binding else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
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

    private struct OfflineOptionsRefreshKey: Equatable {
        let presented: Bool
        let directory: URL?
    }

    private func restoreQueue() {
        windowState.resolveRecoveredQueue(restore: true)
        let offset = session.draftText.utf16.count
        selectionRequest = EditorSelection(offset: offset)
        cursorOffset = offset
    }

    private func composer(_ state: SessionControls) -> some View {
        let isDropTarget = isBackgroundDropTarget || isEditorDropTarget
        let outline = editorFocused || isDropTarget ? RedEyeBrand.accent.opacity(0.45) : RedEyeBrand.hairline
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
                completionKey: { makePopovers().handle($0) },
                dismissCompletion: { makePopovers().dismissCompletion() },
                fileDropTargetChanged: { isEditorDropTarget = $0 },
                dropFiles: { urls in
                    Task { await windowState.attachComposerFiles(urls, to: session) }
                    return true
                }
            )
            .focusSection()
            .frame(height: editorHeight)
            .background {
                if let host = popoversHost {
                    host
                }
            }
            if let chips = attachmentChipsView {
                chips
            }
            composerFooter(state)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(RedEyeBrand.subtleSurface)
                ComposerFileDropDestination(
                    isTargeted: { isBackgroundDropTarget = $0 },
                    performDrop: { urls in
                        Task { await windowState.attachComposerFiles(urls, to: session) }
                        return true
                    }
                )
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(outline, lineWidth: 1 / displayScale)
                .allowsHitTesting(false)
        }
        .onChange(of: windowState.insertPathRequest) { insertPaths() }
    }

    private func makePopovers() -> ComposerPopoversView {
        ComposerPopoversView(
            window: windowState,
            session: session,
            starterRequest: starterRequest,
            cursorOffset: $cursorOffset,
            ignoredCompletion: $ignoredCompletion,
            palette: $palette,
            controller: $completionController,
            replaceDraft: replaceDraft
        )
    }

    private var popoversHost: AnyView? {
        guard !session.draftText.isEmpty || starterRequest != nil || completionController != nil
                || ignoredCompletion != nil else {
            return nil
        }
        return AnyView(
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .modifier(makePopovers())
        )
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
                AnyView(
                    ContextRing(snapshot: usage) { windowState.showSessionInfo(atContext: true) }
                )
            }
            if state.directShellCommandId != nil || shell || session.isRunActive {
                activeSubmitControls(state, shell: shell)
            } else {
                idleSendButton
            }
        }
    }

    private var idleSendButton: some View {
        Button {
            windowState.routeComposerSubmission(steering: false, palette: palette)
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .semibold))
        }
        .buttonStyle(ComposerSendStyle())
        .disabled(!windowState.canSendComposer)
        .accessibilityLabel("Send")
        .help("Send")
    }

    private func activeSubmitControls(_ state: SessionControls, shell: Bool) -> AnyView {
        AnyView(
            HStack(spacing: 4) {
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
        )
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
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .semibold))
            }
        }
        .buttonStyle(ComposerSendStyle())
        .disabled(!windowState.canSendComposer)
        .help(primaryTitle(shell: shell))
    }

    private var attachmentMenu: some View {
        NativePopupMenuButton {
            ComposerAttachmentMenuBuilder.makeMenu(
                attachFile: {
                    let urls = windowState.chooseComposerFiles(insertPaths: false)
                    Task { await windowState.attachComposerFiles(urls, to: session) }
                },
                insertPath: { insertPaths() },
                pasteImage: { _ = windowState.pasteComposerImage() }
            )
        } label: {
            Image(systemName: "paperclip")
                .frame(width: RedEyeMetrics.controlHeight, height: RedEyeMetrics.controlHeight)
                .contentShape(Rectangle())
                .foregroundStyle(isAttachmentMenuHovered ? Color.primary : Color.secondary)
        }
        .fixedSize()
        .background(isAttachmentMenuHovered ? RedEyeBrand.subtleSurface : .clear,
                    in: RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius))
        .onHover { isAttachmentMenuHovered = $0 }
        .help("Attach or drop files, insert a path, or paste an image")
        .accessibilityLabel("Attach")
    }

    private var attachmentChipsView: AnyView? {
        guard !session.attachments.isEmpty else { return nil }
        return AnyView(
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
        )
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
            HStack(spacing: 4) {
                Image(systemName: "cpu")
                Text(verbatim: selected)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.caption)
        }
        .buttonStyle(ComposerControlStyle())
        .disabled(!session.canChooseModelAndThinking)
        .help(answeringLabel.isEmpty ? "Model: \(selected)" : "Model: \(selected)\n\(answeringLabel)")
        .accessibilityLabel("Model: \(selected)")
        .accessibilityValue(answeringLabel)
        .background {
            if let host = pickerPopoverHost(for: .model) {
                host
            }
        }
    }

    private var thinkingPicker: some View {
        let level = session.presentedThinkingLevel.rawValue.capitalized
        return Button { windowState.composerPicker = .thinking } label: {
            HStack(spacing: 4) {
                Image(systemName: "brain")
                Text(verbatim: level)
                    .lineLimit(1)
            }
            .font(.caption)
        }
        .buttonStyle(ComposerControlStyle())
        .disabled(!session.canChooseModelAndThinking)
        .accessibilityLabel("Thinking: \(level)")
        .background {
            if let host = pickerPopoverHost(for: .thinking) {
                host
            }
        }
    }

    private func pickerPopoverHost(for anchor: ComposerPickerAnchor) -> AnyView? {
        guard let request = pickerPresentation.current, request.anchor == anchor else {
            return nil
        }
        return AnyView(
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .popover(isPresented: pickerPresentation.isPresentedBinding(for: request.id), arrowEdge: .bottom) {
                    ComposerPickerPanel(picker: request.picker, session: session)
                }
                .id(request.id)
        )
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
    let fileDropTargetChanged: (Bool) -> Void
    let dropFiles: ([URL]) -> Bool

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
        editor.fileDropTargetChanged = { [weak coordinator = context.coordinator] targeted in
            coordinator?.parent.fileDropTargetChanged(targeted)
        }
        editor.dropFiles = { [weak coordinator = context.coordinator] urls in
            coordinator?.parent.dropFiles(urls) ?? false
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
    var placeholder = ""
    var pasteImage: (() -> Bool)?
    var focusChanged: ((Bool) -> Void)?
    var boundsChanged: (() -> Void)?
    var fileDropTargetChanged: ((Bool) -> Void)?
    var dropFiles: (([URL]) -> Bool)?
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

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if ComposerFileDrop.canAcceptDrag(from: sender.draggingPasteboard) {
            fileDropTargetChanged?(true)
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if ComposerFileDrop.canAcceptDrag(from: sender.draggingPasteboard) {
            return .copy
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        fileDropTargetChanged?(false)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if ComposerFileDrop.canAcceptDrag(from: sender.draggingPasteboard) {
            return true
        }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let urls = ComposerFileDrop.fileURLs(from: sender.draggingPasteboard) {
            fileDropTargetChanged?(false)
            return dropFiles?(urls) ?? false
        }
        return super.performDragOperation(sender)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        fileDropTargetChanged?(false)
        super.concludeDragOperation(sender)
    }
}

enum ComposerAttachmentMenuBuilder {
    @MainActor
    static func makeMenu(
        attachFile: @escaping () -> Void,
        insertPath: @escaping () -> Void,
        pasteImage: @escaping () -> Void
    ) -> NSMenu {
        let menu = NSMenu(title: "Attach")
        menu.autoenablesItems = false
        menu.addItem(NativePopupMenu.makeItem("Attach File…", action: attachFile))
        menu.addItem(NativePopupMenu.makeItem("Insert Path…", action: insertPath))
        menu.addItem(NativePopupMenu.makeItem("Paste Image", action: pasteImage))
        return menu
    }
}

enum ComposerPickerAnchor: Equatable {
    case model
    case thinking

    static func resolve(for picker: ComposerPicker, showsThinking: Bool) -> Self {
        switch picker {
        case .model:
            return .model
        case .thinking:
            return showsThinking ? .thinking : .model
        }
    }
}

@MainActor
@Observable
final class ComposerPickerPresentation {
    struct Request: Equatable {
        let id: UUID
        let draftHandle: SessionHandle
        let picker: ComposerPicker
        let anchor: ComposerPickerAnchor
    }

    private(set) var current: Request?
    @ObservationIgnored private weak var windowState: WindowState?
    @ObservationIgnored private var showsThinking = true
    @ObservationIgnored private var trackingToken = 0
    @ObservationIgnored private var isObserving = false

    func bind(to windowState: WindowState, showsThinking: Bool) {
        if self.windowState === windowState, self.showsThinking == showsThinking, isObserving {
            return
        }
        self.windowState = windowState
        self.showsThinking = showsThinking
        isObserving = true
        reconcile()
    }

    func unbind() {
        trackingToken &+= 1
        isObserving = false
        windowState = nil
        if current != nil {
            current = nil
        }
    }

    func dismiss(id: UUID) {
        guard let current, current.id == id else { return }
        self.current = nil
        if let windowState,
           windowState.activeDraftHandle == current.draftHandle,
           windowState.composerPicker == current.picker {
            windowState.composerPicker = nil
        }
    }

    func isPresentedBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { [weak self] in
                self?.current?.id == id
            },
            set: { [weak self] isPresented in
                if !isPresented {
                    self?.dismiss(id: id)
                }
            }
        )
    }

    private func reconcile() {
        guard isObserving, let windowState else {
            if current != nil {
                current = nil
            }
            return
        }
        trackingToken &+= 1
        let token = trackingToken
        let (requestedPicker, draftHandle) = withObservationTracking {
            (windowState.composerPicker, windowState.activeDraftHandle)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.trackingToken == token else { return }
                self.reconcile()
            }
        }
        apply(picker: requestedPicker, draftHandle: draftHandle, showsThinking: showsThinking)
    }

    private func apply(picker: ComposerPicker?, draftHandle: SessionHandle, showsThinking: Bool) {
        guard let picker else {
            if current != nil {
                current = nil
            }
            return
        }
        let anchor = ComposerPickerAnchor.resolve(for: picker, showsThinking: showsThinking)
        if let current,
           current.draftHandle == draftHandle,
           current.picker == picker,
           current.anchor == anchor {
            return
        }
        current = Request(id: UUID(), draftHandle: draftHandle, picker: picker, anchor: anchor)
    }
}

enum ComposerFileDrop {
    static func validatedFileURLs(from urls: [URL]) -> [URL]? {
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return nil }
        return urls
    }

    @MainActor
    static func fileURLs(from pasteboard: NSPasteboard) -> [URL]? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
            return nil
        }
        return validatedFileURLs(from: urls)
    }

    @MainActor
    static func canAcceptDrag(from pasteboard: NSPasteboard) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return pasteboard.canReadObject(forClasses: [NSURL.self], options: options)
    }
}

private struct ComposerFileDropDestination: NSViewRepresentable {
    let isTargeted: (Bool) -> Void
    let performDrop: ([URL]) -> Bool

    func makeNSView(context: Context) -> ComposerFileDropNSView {
        let view = ComposerFileDropNSView()
        view.isTargeted = isTargeted
        view.performDrop = performDrop
        return view
    }

    func updateNSView(_ nsView: ComposerFileDropNSView, context: Context) {
        nsView.isTargeted = isTargeted
        nsView.performDrop = performDrop
    }
}

private final class ComposerFileDropNSView: NSView {
    var isTargeted: ((Bool) -> Void)?
    var performDrop: (([URL]) -> Bool)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard ComposerFileDrop.canAcceptDrag(from: sender.draggingPasteboard) else { return [] }
        isTargeted?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        ComposerFileDrop.canAcceptDrag(from: sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isTargeted?(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        ComposerFileDrop.canAcceptDrag(from: sender.draggingPasteboard)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted?(false)
        guard let urls = ComposerFileDrop.fileURLs(from: sender.draggingPasteboard) else { return false }
        return performDrop?(urls) ?? false
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        isTargeted?(false)
    }
}
