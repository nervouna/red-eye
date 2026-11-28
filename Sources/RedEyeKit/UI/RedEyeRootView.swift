import SwiftUI

public struct RedEyeRootView: View {
    @State private var windowState: WindowState

    public init(draftText: String = "", preferencesStore: PreferencesStore? = PreferencesStore()) {
        _windowState = State(initialValue: WindowState(draftText: draftText, preferencesStore: preferencesStore))
    }

    public init(windowState: WindowState) {
        _windowState = State(initialValue: windowState)
    }

    public var body: some View {
        let layout = windowState.effectiveLayout

        GeometryReader { geometry in
            ZStack {
                HSplitView {
                    if layout.conversations == .inline {
                        ConversationsSidebarView(windowState: windowState)
                            .frame(
                                minWidth: AppPreferences.conversationsWidthRange.lowerBound,
                                idealWidth: layout.conversationsWidth,
                                maxWidth: AppPreferences.conversationsWidthRange.upperBound
                            )
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.width
                            } action: { newWidth in
                                guard newWidth > 0 else { return }
                                windowState.updatePanelWidth(panel: .conversations, width: Double(newWidth))
                            }
                    }

                    ConversationWorkspaceView(windowState: windowState)

                    if layout.sessionInfo == .inline {
                        SessionInfoInspectorView(windowState: windowState)
                            .frame(
                                minWidth: AppPreferences.sessionInfoWidthRange.lowerBound,
                                idealWidth: layout.sessionInfoWidth,
                                maxWidth: AppPreferences.sessionInfoWidthRange.upperBound
                            )
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.width
                            } action: { newWidth in
                                guard newWidth > 0 else { return }
                                windowState.updatePanelWidth(panel: .sessionInfo, width: Double(newWidth))
                            }
                    }
                }

                if layout.conversations == .overlay {
                    overlayContainer(alignment: .leading) {
                        ConversationsSidebarView(windowState: windowState)
                            .frame(width: layout.conversationsWidth)
                            .background(.regularMaterial)
                    } onDismiss: {
                        windowState.dismissOverlay(.conversations)
                    }
                }

                if layout.sessionInfo == .overlay {
                    overlayContainer(alignment: .trailing) {
                        SessionInfoInspectorView(windowState: windowState)
                            .frame(width: layout.sessionInfoWidth)
                            .background(.regularMaterial)
                    } onDismiss: {
                        windowState.dismissOverlay(.sessionInfo)
                    }
                }
            }
            .onAppear {
                windowState.windowWidth = geometry.size.width
            }
            .onChange(of: geometry.size.width) { _, newWidth in
                windowState.windowWidth = newWidth
            }
        }
        .frame(minWidth: WindowLayoutPolicy.minimumCenterWidth, minHeight: 320)
        .navigationTitle(windowState.selectedConversationTitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    windowState.toggleConversations()
                } label: {
                    Label("Conversations", systemImage: "sidebar.left")
                }
                .accessibilityLabel("Show or Hide Conversations")
            }

            ToolbarItem(placement: .navigation) {
                Button {
                    windowState.newConversation()
                } label: {
                    Label("New", systemImage: "square.and.pencil")
                }
                .accessibilityLabel("New Conversation")
            }

            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(windowState.selectedConversationTitle).font(.headline).lineLimit(1)
                    if let activity {
                        Text(activity).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    windowState.findInConversation()
                } label: {
                    Label("Find", systemImage: "magnifyingglass")
                }
                .accessibilityLabel("Find in Conversation")
            }

            ToolbarItem(placement: .primaryAction) {
                if windowState.session.isRunActive {
                    Button("Stop Run", systemImage: "stop.circle", action: windowState.session.stopRun)
                        .disabled(!windowState.session.canStopRun)
                }
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    windowState.toggleSessionInfo()
                } label: {
                    Label("Session Info", systemImage: "sidebar.right")
                }
                .accessibilityLabel("Show or Hide Session Info")
            }
        }
        .focusedSceneValue(\.windowState, windowState)
    }

    private var activity: String? {
        let state = windowState.session.controls
        if !state.blockingDialogs.isEmpty { return "Needs Input" }
        switch state.runPhase {
        case .working: return "Working"
        case .retrying: return "Retrying"
        case .compacting: return "Compacting"
        case .stopping: return "Stopping"
        case .interrupted: return "Interrupted"
        case .idle: return nil
        }
    }

    private func overlayContainer<Content: View>(
        alignment: Alignment,
        @ViewBuilder content: () -> Content,
        onDismiss: @escaping () -> Void
    ) -> some View {
        ZStack(alignment: alignment) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            content()
                .frame(maxHeight: .infinity)
                .shadow(radius: 8)
        }
    }
}
