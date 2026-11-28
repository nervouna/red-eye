import SwiftUI

public struct ConversationWorkspaceView: View {
    @Bindable private var windowState: WindowState
    @FocusState private var isComposerFocused: Bool
    @State private var selectedModelPlaceholder = "Pi default"
    @State private var selectedThinkingPlaceholder = "Default"
    @MainActor private static var hasReportedLaunchReady = false

    public init(windowState: WindowState) {
        self.windowState = windowState
    }

    private var canSend: Bool {
        !windowState.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        VStack(spacing: 0) {
            if windowState.isTranscriptSearchPresented {
                findBar
                Divider()
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    emptyStateHeader
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            composerView
                .onAppear {
                    reportLaunchReadyIfNeeded()
                }
        }
        .frame(minWidth: WindowLayoutPolicy.minimumCenterWidth, maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if windowState.focusTarget == .composer {
                isComposerFocused = true
            }
        }
        .onChange(of: windowState.focusRequestCounter) { _, _ in
            if windowState.focusTarget == .composer {
                isComposerFocused = true
            }
        }
    }

    private var findBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Find in conversation...", text: $windowState.transcriptSearchQuery)
                .textFieldStyle(.plain)
                .accessibilityLabel("Find in conversation")
            Button("Done") {
                windowState.isTranscriptSearchPresented = false
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var emptyStateHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(windowState.selectedConversationTitle)
                .font(.title3)
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)

            Button {
            } label: {
                Label(
                    windowState.selectedWorkspacePath ?? "Choose Workspace…",
                    systemImage: "folder"
                )
            }
            .buttonStyle(.link)
            .accessibilityLabel("Choose Workspace")
        }
        .padding(.vertical, 8)
    }

    private var composerView: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if windowState.draftText.isEmpty {
                    Text("Message Pi...")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }

                TextEditor(text: $windowState.draftText)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($isComposerFocused)
                    .frame(minHeight: 56, maxHeight: 140)
                    .accessibilityLabel("Message composer")
            }

            HStack(spacing: 10) {
                Button {
                } label: {
                    Label("Attach", systemImage: "paperclip")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Attach file")

                Picker("Model", selection: $selectedModelPlaceholder) {
                    Text("Pi default").tag("Pi default")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityLabel("Model")

                Picker("Thinking", selection: $selectedThinkingPlaceholder) {
                    Text("Default").tag("Default")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityLabel("Thinking level")

                contextRingPlaceholder

                Spacer()

                Button("Send") {
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSend)
                .accessibilityLabel("Send message")
            }
        }
        .padding(12)
        .background(.background)
    }

    private var contextRingPlaceholder: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.35), lineWidth: 2)
                .frame(width: 22, height: 22)
            Text("-")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Context not available")
    }

    private func reportLaunchReadyIfNeeded() {
        guard !Self.hasReportedLaunchReady else { return }
        guard let readyPath = ProcessInfo.processInfo.environment["REDEYE_LAUNCH_READY_FILE"],
              !readyPath.isEmpty else {
            return
        }
        Self.hasReportedLaunchReady = true
        let timestamp = String(format: "%.6f", Date().timeIntervalSince1970)
        let url = URL(fileURLWithPath: readyPath)
        try? Data(timestamp.utf8).write(to: url, options: [.atomic])
    }
}
