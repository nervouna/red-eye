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
        let discoverLibrary = libraryWasActivated && windowState.canDiscoverLibrary

        GeometryReader { geometry in
            ZStack {
                HSplitView {
                    if layout.conversations == .inline {
                        conversationsSidebar
                            .padding(.top, chromeHeight)
                            .frame(
                                minWidth: AppPreferences.conversationsWidthRange.lowerBound,
                                idealWidth: layout.conversationsWidth,
                                maxWidth: AppPreferences.conversationsWidthRange.upperBound
                            )
                            .splitPaneBounds(.conversations)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.width
                            } action: { newWidth in
                                guard newWidth > 0 else { return }
                                windowState.updatePanelWidth(panel: .conversations, width: Double(newWidth))
                            }
                            .ignoresSafeArea(.container, edges: .top)
                    }

                    conversationPaper(layout: layout)
                        .splitPaneBounds(.paper)
                        .ignoresSafeArea(.container, edges: .top)

                    if layout.sessionInfo == .inline {
                        sessionInfoInspector
                            .padding(.top, RedEyeMetrics.paperInset)
                            .frame(
                                minWidth: AppPreferences.sessionInfoWidthRange.lowerBound,
                                idealWidth: layout.sessionInfoWidth,
                                maxWidth: AppPreferences.sessionInfoWidthRange.upperBound
                            )
                            .splitPaneBounds(.sessionInfo)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.width
                            } action: { newWidth in
                                guard newWidth > 0 else { return }
                                windowState.updatePanelWidth(panel: .sessionInfo, width: Double(newWidth))
                            }
                            .ignoresSafeArea(.container, edges: .top)
                    }
                }
                .overlayPreferenceValue(SplitPaneBounds.self) { bounds in
                    SplitDividerCover(bounds: bounds)
                }

                if layout.conversations == .overlay {
                    overlayContainer(alignment: .leading) {
                        conversationsSidebar
                            .padding(.top, chromeHeight)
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
                    .padding(.top, layout.conversations == .inline ? chromeHeight : 2 * chromeHeight)
                    .transition(reduceMotion ? .identity : .opacity)
                }
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 0) {
                    dragRegion.frame(width: RedEyeMetrics.trafficLightClearance)
                    leadingControls(showAttention: layout.conversations == .collapsed)
                }
                .frame(height: chromeHeight)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: layout.conversations)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: layout.sessionInfo)
            .onAppear {
                windowState.windowWidth = geometry.size.width - paperHorizontalInset
            }
            .onChange(of: geometry.size.width) { _, newWidth in
                windowState.windowWidth = newWidth - paperHorizontalInset
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: WindowLayoutPolicy.minimumCenterWidth + paperHorizontalInset, minHeight: 320)
        .background {
            VisualEffectSurface(material: .sidebar, blendingMode: .behindWindow)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .navigationTitle(windowState.selectedConversationTitle)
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
        .focusedSceneValue(\.windowState, windowState)
    }

    private var paperHorizontalInset: CGFloat { 2 * RedEyeMetrics.paperInset }

    private var chromeHeight: CGFloat {
        RedEyeMetrics.controlHeight + 2 * RedEyeMetrics.paperInset
    }

    private func leadingControls(showAttention: Bool) -> some View {
        let needsInputCount = showAttention ? windowState.backgroundNeedsInput.count : 0
        return HStack(spacing: 3) {
            chromeButton(
                needsInputCount > 0 ? "Show or Hide Conversations, Needs Input" : "Show or Hide Conversations",
                symbol: "sidebar.left"
            ) {
                windowState.toggleConversations()
            }
            .overlay(alignment: .topTrailing) {
                if needsInputCount > 0 {
                    Circle()
                        .fill(RedEyeBrand.needsInput)
                        .frame(width: 5, height: 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityAddTraits(windowState.effectiveLayout.conversations != .collapsed ? .isSelected : [])

            chromeButton("New Conversation", symbol: "plus") { windowState.newConversation() }
            if needsInputCount > 0 {
                chromeButton(
                    "Needs Input (\(needsInputCount))",
                    symbol: "exclamationmark.bubble",
                    emphasis: RedEyeBrand.needsInput
                ) {
                    windowState.jumpToNeedsInput()
                }
                .help("Jump to the next conversation needing input")
            }
        }
    }

    private func conversationPaper(layout: WindowLayoutResult) -> some View {
        let shape = RoundedRectangle(cornerRadius: RedEyeMetrics.paperRadius)
        return VStack(spacing: 0) {
            conversationHeader(layout: layout)
            ConversationWorkspaceView(windowState: windowState)
        }
        .background {
            shape.fill(RedEyeBrand.canvasSurface)
                .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(RedEyeBrand.hairline, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .padding(RedEyeMetrics.paperInset)
        .padding(.top, layout.conversations == .inline ? 0 : chromeHeight)
    }

    private func conversationHeader(layout: WindowLayoutResult) -> some View {
        HStack(spacing: 8) {
            Text(windowState.selectedConversationTitle)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .layoutPriority(1)
            if let path = windowState.selectedWorkspacePath {
                Text(verbatim: NSString(string: path).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
            }
            Spacer(minLength: 0)
            activityIndicator
            if windowState.session.isRunActive {
                chromeButton("Stop Run", symbol: "stop.circle.fill", emphasis: RedEyeBrand.accent) {
                    windowState.session.stopRun()
                }
                    .disabled(!windowState.session.canStopRun)
                    .help("Stop active run")
            }
            chromeButton("Show or Hide Session Info", symbol: "sidebar.right") {
                windowState.toggleSessionInfo()
            }
            .accessibilityAddTraits(layout.sessionInfo != .collapsed ? .isSelected : [])
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: RedEyeMetrics.controlHeight + RedEyeMetrics.paperInset)
        .background { dragRegion }
    }

    private var dragRegion: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .accessibilityHidden(true)
    }

    @ViewBuilder private var activityIndicator: some View {
        let controls = windowState.session.controls
        let activity = windowState.conversationActivity
        if !controls.blockingDialogs.isEmpty {
            ConversationStatusSymbol(symbol: "circle.circle", color: RedEyeBrand.needsInput, label: activity)
        } else if case .interrupted = controls.runPhase {
            ConversationStatusSymbol(symbol: "exclamationmark.circle.fill", color: RedEyeBrand.accent, label: activity)
        } else if !activity.isEmpty || controls.workerPhase == .starting || windowState.session.isRunActive {
            ConversationStatusSymbol(
                symbol: "circle.dotted",
                color: RedEyeBrand.working,
                label: activity.isEmpty ? "Starting…" : activity
            )
        }
    }

    private func chromeButton(
        _ label: String,
        symbol: String,
        emphasis: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .frame(width: RedEyeMetrics.controlHeight, height: RedEyeMetrics.controlHeight)
                .contentShape(Rectangle())
                .modifier(NeutralIconForeground(emphasis: emphasis))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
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
                .onTapGesture(perform: onDismiss)

            content()
                .frame(maxHeight: .infinity)
                .shadow(radius: 8)
        }
    }
}
