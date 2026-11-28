import AppKit
import SwiftUI

public struct ConversationWorkspaceView: View {
    @Bindable private var windowState: WindowState
    @MainActor private static var hasReportedLaunchReady = false

    public init(windowState: WindowState) {
        self.windowState = windowState
    }

    public var body: some View {
        let session = windowState.session
        VStack(spacing: 0) {
            if windowState.isTranscriptSearchPresented {
                findBar
                Divider()
            }
            workspaceHeader(session)
            Divider()
            TranscriptTimelineView(session: session, query: windowState.transcriptSearchQuery)
                .id(windowState.activeDraftHandle)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            ConversationInputView(windowState: windowState, session: session)
                .onAppear { reportLaunchReadyIfNeeded() }
        }
        .frame(minWidth: WindowLayoutPolicy.minimumCenterWidth, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var findBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in conversation...", text: $windowState.transcriptSearchQuery)
                .textFieldStyle(.plain)
                .accessibilityLabel("Find in conversation")
            Button("Done") {
                windowState.isTranscriptSearchPresented = false
                windowState.transcriptSearchQuery = ""
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func workspaceHeader(_ session: SessionCoordinator) -> some View {
        let state = session.controls
        return HStack {
            if state.workerPhase == .dormant || (state.workerPhase != .ready && state.sessionFile == nil) {
                Button(action: windowState.chooseWorkspace) {
                    Label(windowState.selectedWorkspacePath ?? "Choose Workspace…", systemImage: "folder")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.link)
                .accessibilityLabel("Choose Workspace")
                .disabled(state.workerPhase == .starting || state.workerPhase == .stopping)
            } else if let path = windowState.selectedWorkspacePath {
                Label(path, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                    .help(path)
            }
            Spacer()
            if let file = state.sessionFile, let directory = state.workingDirectory,
               state.workerPhase == .closed || failed(state.workerPhase) {
                Button("Resume Conversation") {
                    session.resumeSavedSession(sessionFile: file, workingDirectory: directory)
                }
            } else if state.workerPhase == .starting {
                ProgressView().controlSize(.small).accessibilityLabel("Starting Pi")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func failed(_ phase: WorkerPhase) -> Bool {
        if case .failed = phase { return true }
        return false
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
                        Button("Choose Pi…", action: windowState.choosePiExecutable)
                    }
                    Button("Dismiss", systemImage: "xmark") { session.dismissError() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            deliveryStrip(state)
            let notices = Array(state.notices.suffix(3))
            ForEach(notices) { notice in Text(verbatim: notice.message).font(.callout) }
            widgets(state.widgetsAbove)
            if let dialog = state.blockingDialogs.first {
                ExtensionDialogCardView(dialog: dialog, remaining: state.blockingDialogs.count - 1) { answer in
                    session.answerDialog(dialog.id, response: answer)
                } cancel: {
                    session.cancelDialog(dialog.id)
                }
                .id(dialog.id)
            }
            composer(state)
            widgets(state.widgetsBelow)
            ForEach(state.statuses.keys.sorted(), id: \.self) { key in
                Text(verbatim: state.statuses[key] ?? "").font(.caption)
            }
        }
        .padding(12)
        .background(.background)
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
                Button("Insert Prefill") { session.acceptPrefill(true) }
                Button("Discard Prefill") { session.acceptPrefill(false) }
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
        let hasText = !state.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let shell = state.draftText.hasPrefix("!")
        let lineCount = state.draftText.prefix(4096).filter(\.isNewline).prefix(6).count
        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                ComposerEditor(
                    text: $windowState.draftText,
                    focusRequest: windowState.focusTarget == .composer ? windowState.focusRequestCounter : nil,
                    submit: windowState.submitDraft
                )
                .focusSection()
                if state.draftText.isEmpty {
                    Text("Message Pi…")
                        .foregroundStyle(.tertiary)
                        .padding(6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: min(140, 54 + CGFloat(lineCount) * 17))
            HStack {
                Button {
                    if windowState.effectiveLayout.sessionInfo == .collapsed { windowState.toggleSessionInfo() }
                } label: {
                    Text("–").font(.caption2)
                        .frame(width: 20, height: 20)
                        .background(Circle().strokeBorder(.secondary.opacity(0.4), lineWidth: 2))
                }
                .buttonStyle(.plain)
                .help("Context not available")
                .accessibilityLabel("Context not available")
                Text(state.thinkingLevel.map { "Thinking: \($0.rawValue)" } ?? "Pi default")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if state.directShellCommandId != nil {
                    Button("Stop Shell Command", action: session.stopDirectShell)
                } else {
                    if session.isRunActive && !shell {
                        Button("Steer Next Turn", action: session.steerNextTurn)
                            .disabled(!session.canSubmit || !hasText)
                    }
                    Button(primaryTitle(shell: shell), action: windowState.submitDraft)
                        .buttonStyle(.borderedProminent)
                        .disabled(!session.canSubmit || !hasText)
                }
            }
        }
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

private struct ComposerEditor: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: Int?
    let submit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let editor = ComposerTextView(frame: scroll.contentView.bounds)
        editor.delegate = context.coordinator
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
        editor.minSize = NSSize(width: 0, height: 54)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel("Message composer")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? ComposerTextView else { return }
        let coordinator = context.coordinator
        coordinator.parent = self
        if editor.string != text, !editor.hasMarkedText() { editor.string = text }
        if let focusRequest, coordinator.lastFocusRequest != focusRequest {
            coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { [weak editor, weak coordinator] in
                guard coordinator?.parent.focusRequest == focusRequest, let editor else { return }
                editor.window?.makeFirstResponder(editor)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerEditor
        var lastFocusRequest: Int?

        init(_ parent: ComposerEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? ComposerTextView, !editor.hasMarkedText() else { return }
            parent.text = editor.string
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)),
                  let editor = textView as? ComposerTextView, !editor.receivesCompositionReturn,
                  !editor.hasMarkedText() else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return false }
            if parent.text != editor.string { parent.text = editor.string }
            parent.submit()
            return true
        }
    }
}

private final class ComposerTextView: NSTextView {
    private(set) var receivesCompositionReturn = false

    override func keyDown(with event: NSEvent) {
        receivesCompositionReturn = hasMarkedText()
        defer { receivesCompositionReturn = false }
        super.keyDown(with: event)
    }
}
