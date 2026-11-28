import SwiftUI

public struct RedEyeRootView: View {
    @State private var windowState: WindowState
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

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
        .onChange(of: appearsActive, initial: true) {
            if appearsActive { windowState.application?.keyWindow = windowState }
        }
        .onDisappear { windowState.inspector.cancel() }
        .onChange(of: windowState.application?.historyRoots) { _, roots in
            guard let roots else { return }
            windowState.preferences.extraSessionRoots = roots
            windowState.refreshLibrary()
        }
        .onChange(of: windowState.settingsRequest) { openSettings() }
        .onChange(of: windowState.shortcutsRequest) { openWindow(id: RedEyeCommands.shortcutsWindowID) }
        .sheet(item: $windowState.presentation) { presentation in
            WindowSheet(window: windowState, presentation: presentation, session: windowState.session)
                .id(presentation)
        }
        .task(id: LibraryDiscoveryTask(visible: windowState.canDiscoverLibrary, revision: windowState.libraryScanRevision)) {
            await windowState.discoverLibrary()
        }
        .onChange(of: windowState.boundLibraryPaths) { old, new in
            windowState.persistBoundLibraryReferences(new.filter { !old.contains($0) })
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    windowState.toggleConversations()
                } label: {
                    Label(
                        windowState.backgroundNeedsInput.count > 0 ? "Conversations: Needs Input" : "Conversations",
                        systemImage: windowState.backgroundNeedsInput.count > 0 ? "sidebar.left.badge.exclamationmark" : "sidebar.left"
                    )
                }
                .accessibilityLabel(windowState.backgroundNeedsInput.count > 0 ? "Show or Hide Conversations, Needs Input" : "Show or Hide Conversations")
                .accessibilityAddTraits(layout.conversations != .collapsed ? .isSelected : [])
            }

            ToolbarItem(placement: .navigation) {
                if windowState.backgroundNeedsInput.count > 0 {
                    Button {
                        windowState.jumpToNeedsInput()
                    } label: {
                        Label("Needs Input (\(windowState.backgroundNeedsInput.count))", systemImage: "exclamationmark.bubble")
                    }
                    .help("Jump to the next conversation needing input")
                }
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
                    Button("Stop Run", systemImage: "stop.circle") { windowState.session.stopRun() }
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

    private struct LibraryDiscoveryTask: Equatable {
        let visible: Bool
        let revision: Int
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
