import SwiftUI

struct ComposerActivityView: View {
    private let windowState: WindowState
    private let session: SessionCoordinator
    private let state: SessionControls
    private let error: String?
    private let pending: ConcurrentSubmission?
    private let isSending: Bool
    private let restoreQueue: () -> Void

    init?(windowState: WindowState, session: SessionCoordinator, state: SessionControls,
          restoreQueue: @escaping () -> Void) {
        let error = ComposerDeliveryCopy.error(submission: state.submission, lastError: state.lastError)
        let pending = windowState.concurrentSubmission.flatMap { $0.handle == session.librarySummary.handle ? $0 : nil }
        let isSending = if case .sending = state.submission { true } else { false }
        guard isSending || error != nil || pending != nil || state.isReconcilingHistory || state.pendingPrefill != nil
            || !state.queue.steering.isEmpty || !state.queue.followUp.isEmpty || !state.queue.recoveredQueueText.isEmpty
            || !state.notices.isEmpty || !state.widgetsAbove.isEmpty || !state.blockingDialogs.isEmpty
            || windowState.composerError != nil || windowState.terminalHandoff != nil else { return nil }
        self.windowState = windowState
        self.session = session
        self.state = state
        self.error = error
        self.pending = pending
        self.isSending = isSending
        self.restoreQueue = restoreQueue
    }

    var body: some View {
        Group {
            if let error {
                HStack(alignment: .top) {
                    noticeLabel(error, icon: "exclamationmark.triangle", tint: RedEyeBrand.needsInput)
                        .textSelection(.enabled)
                    Spacer(minLength: 4)
                    if state.workerPhase == .ready || state.workerPhase == .starting {
                        Button("Reset Session") { Task { await session.shutdown() } }
                    } else if case .failed = state.workerPhase, state.sessionFile == nil {
                        Button("Choose Pi…") { windowState.choosePiExecutable() }
                    }
                    Button("Dismiss", systemImage: "xmark") { session.dismissError() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
                .modifier(ComposerNoticeSurface())
            }
            deliveryStrip(state)
            if !state.notices.isEmpty {
                ForEach(state.notices.suffix(3)) { notice in
                    noticeLabel(notice.message, icon: noticeIcon(notice.notifyType), tint: noticeColor(notice.notifyType))
                        .modifier(ComposerNoticeSurface())
                }
            }
            composerFeedback
            if !state.widgetsAbove.isEmpty {
                ComposerWidgetsView(widgets: state.widgetsAbove)
            }
            if let dialog = state.blockingDialogs.first {
                ExtensionDialogCardView(dialog: dialog, remaining: state.blockingDialogs.count - 1, focusRequest: windowState.requestFocusRevision) { answer in
                    session.answerDialog(dialog.id, response: answer)
                } cancel: {
                    session.cancelDialog(dialog.id)
                }
                .id(dialog.id)
            }
        }
    }

    @ViewBuilder private var composerFeedback: some View {
        if let error = windowState.composerError {
            HStack {
                noticeLabel(error, icon: "info.circle", tint: RedEyeBrand.needsInput)
                Spacer(minLength: 4)
                Button("Dismiss") { windowState.composerError = nil }
            }
            .modifier(ComposerNoticeSurface())
        }
        if let handoff = windowState.terminalHandoff {
            HStack {
                noticeLabel(handoff, icon: "terminal", tint: .secondary)
                Spacer(minLength: 4)
                Button("Dismiss") { windowState.terminalHandoff = nil }
            }
            .modifier(ComposerNoticeSurface())
        }
        if let pending {
            VStack(alignment: .leading, spacing: 6) {
                noticeLabel("Another conversation is working in this folder. Both can change the same files.",
                            icon: "exclamationmark.triangle", tint: RedEyeBrand.needsInput)
                    .help(pending.directory.path)
                HStack {
                    Button("Cancel") { windowState.concurrentSubmission = nil }
                    Button("Run Anyway") { windowState.confirmConcurrentSubmission(pending) }
                }
            }
            .modifier(ComposerNoticeSurface())
        }
    }

    private func noticeLabel(_ message: String, icon: String, tint: Color) -> some View {
        Label {
            Text(verbatim: message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: icon).foregroundStyle(tint)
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
        case .some(.warning): RedEyeBrand.needsInput
        case .some(.error): RedEyeBrand.accent
        default: .secondary
        }
    }

    @ViewBuilder private func deliveryStrip(_ state: SessionControls) -> some View {
        if isSending {
            Label("Sending…", systemImage: "arrow.up.circle").font(.caption)
        }
        if state.isReconcilingHistory {
            Label("Reading Conversation…", systemImage: "clock").font(.caption)
        }
        queue("Steering", state.queue.steering)
        queue("Send Next", state.queue.followUp)
        let unsent = state.queue.recoveredQueueText
        if !unsent.isEmpty { recoveryCard(unsent) }
        if let prefill = state.pendingPrefill {
            VStack(alignment: .leading, spacing: 6) {
                Label("Suggested Input", systemImage: "text.insert")
                    .font(.callout.weight(.semibold))
                Text(verbatim: prefill).lineLimit(2).foregroundStyle(.secondary)
                HStack {
                    Button("Insert") { session.acceptPrefill(true) }
                    Button("Replace") { session.replaceWithPrefill() }
                    Button("Dismiss") { session.acceptPrefill(false) }
                }
            }
            .modifier(ComposerNoticeSurface())
        }
    }

    private func recoveryCard(_ messages: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("Unsent Messages", systemImage: "tray")
                    .font(.callout.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(messages.count, format: .number)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RedEyeBrand.subtleSurface, in: Capsule())
            }
            Text(verbatim: messages[0]).lineLimit(2).foregroundStyle(.secondary)
            HStack {
                Button("Restore to Input", action: restoreQueue)
                Button("Dismiss") { windowState.resolveRecoveredQueue(restore: false) }
            }
        }
        .modifier(ComposerNoticeSurface())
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
}

struct ComposerWidgetsView: View {
    let widgets: [String: [String]]

    var body: some View {
        ForEach(widgets.keys.sorted(), id: \.self) { key in
            Text(verbatim: widgets[key, default: []].joined(separator: "\n")).font(.caption.monospaced())
        }
    }
}

private struct ComposerNoticeSurface: ViewModifier {
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius)
        content
            .font(.callout)
            .controlSize(.small)
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RedEyeBrand.elevatedSurface, in: shape)
            .overlay {
                shape.strokeBorder(RedEyeBrand.hairline, lineWidth: 1 / displayScale)
                    .allowsHitTesting(false)
            }
    }
}
