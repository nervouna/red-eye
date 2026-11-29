import SwiftUI

public struct RedEyeRootView: View {
    @State private var windowState: WindowState
    @State private var libraryWasActivated = false
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        let needsInputCount = windowState.backgroundNeedsInput.count
        let discoverLibrary = libraryWasActivated && windowState.canDiscoverLibrary

        GeometryReader { geometry in
            ZStack {
                HSplitView {
                    if layout.conversations == .inline {
                        conversationsSidebar
                            .background(.ultraThinMaterial)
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
                        sessionInfoInspector
                            .background(.ultraThinMaterial)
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
                        conversationsSidebar
                            .frame(width: layout.conversationsWidth)
                            .background(.regularMaterial)
                    } onDismiss: {
                        windowState.dismissOverlay(.conversations)
                    }
                    .transition(reduceMotion ? .identity : .opacity)
                }

                if layout.sessionInfo == .overlay {
                    overlayContainer(alignment: .trailing) {
                        sessionInfoInspector
                            .frame(width: layout.sessionInfoWidth)
                            .background(.regularMaterial)
                    } onDismiss: {
                        windowState.dismissOverlay(.sessionInfo)
                    }
                    .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: layout.conversations)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: layout.sessionInfo)
            .onAppear {
                windowState.windowWidth = geometry.size.width
            }
            .onChange(of: geometry.size.width) { _, newWidth in
                windowState.windowWidth = newWidth
            }
        }
        .frame(minWidth: WindowLayoutPolicy.minimumCenterWidth, minHeight: 320)
        .navigationTitle(windowState.selectedConversationTitle)
        .navigationSubtitle(windowState.navigationSubtitle)
        .onChange(of: appearsActive, initial: true) {
            if appearsActive { windowState.application?.keyWindow = windowState }
        }
        .onChange(of: appearsActive && windowState.hasPresentedComposer, initial: true) { _, composerIsActive in
            if composerIsActive { libraryWasActivated = true }
        }
        .onDisappear { windowState.presentedInspector?.cancel() }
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
        .task(id: LibraryDiscoveryTask(visible: discoverLibrary, revision: windowState.libraryScanRevision)) {
            guard discoverLibrary else { return }
            await windowState.discoverLibrary()
        }
        .onChange(of: windowState.boundLibraryPaths) { old, new in
            windowState.persistBoundLibraryReferences(new.filter { !old.contains($0) })
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    windowState.toggleConversations()
                } label: {
                    Label(
                        needsInputCount > 0 ? "Conversations: Needs Input" : "Conversations",
                        systemImage: needsInputCount > 0 ? "sidebar.left.badge.exclamationmark" : "sidebar.left"
                    )
                }
                .accessibilityLabel(needsInputCount > 0 ? "Show or Hide Conversations, Needs Input" : "Show or Hide Conversations")
                .accessibilityAddTraits(layout.conversations != .collapsed ? .isSelected : [])

                if needsInputCount > 0 {
                    Button {
                        windowState.jumpToNeedsInput()
                    } label: {
                        Label("Needs Input (\(needsInputCount))", systemImage: "exclamationmark.bubble")
                    }
                    .help("Jump to the next conversation needing input")
                }

                Button {
                    windowState.newConversation()
                } label: {
                    Label("New", systemImage: "square.and.pencil")
                }
                .accessibilityLabel("New Conversation")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    windowState.findInConversation()
                } label: {
                    Label("Find", systemImage: "magnifyingglass")
                }
                .accessibilityLabel("Find in Conversation")

                if windowState.session.isRunActive {
                    Button {
                        windowState.session.stopRun()
                    } label: {
                        Label("Stop Run", systemImage: "stop.circle.fill")
                    }
                    .tint(.red)
                    .disabled(!windowState.session.canStopRun)
                    .help("Stop active run")
                }

                Button {
                    windowState.toggleSessionInfo()
                } label: {
                    Label("Session Info", systemImage: "sidebar.right")
                }
                .accessibilityLabel("Show or Hide Session Info")
                .accessibilityAddTraits(layout.sessionInfo != .collapsed ? .isSelected : [])
            }
        }
        .focusedSceneValue(\.windowState, windowState)
    }

    private struct LibraryDiscoveryTask: Equatable {
        let visible: Bool
        let revision: Int
    }

    @ViewBuilder private var conversationsSidebar: some View {
        if windowState.hasPresentedComposer {
            ConversationsSidebarView(windowState: windowState)
        } else {
            Color.clear
        }
    }

    @ViewBuilder private var sessionInfoInspector: some View {
        if windowState.hasPresentedComposer {
            SessionInfoInspectorView(windowState: windowState)
        } else {
            Color.clear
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
