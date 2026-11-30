import SwiftUI

private struct ConversationPaneBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let bounds = nextValue() { value = bounds }
    }
}

public struct RedEyeRootView: View {
    @State private var windowState: WindowState
    @State private var libraryWasActivated = false
    @State private var sheetPresentation = WindowSheetPresentation()
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openSettings) private var openSettings

    public init(draftText: String = "", preferencesStore: PreferencesStore? = PreferencesStore()) {
        _windowState = State(initialValue: WindowState(draftText: draftText, preferencesStore: preferencesStore))
    }

    public init(windowState: WindowState) {
        _windowState = State(initialValue: windowState)
    }

    public var body: some View {
        let discoverLibrary = libraryWasActivated && windowState.canDiscoverLibrary

        GeometryReader { geometry in
            let layout = windowState.layout(atWidth: geometry.size.width)
            let hasBackgroundNeedsInput = layout.conversations == .collapsed && windowState.backgroundNeedsInput.count > 0
            let headerMetrics = WindowLayoutPolicy.headerMetrics(
                conversations: layout.conversations,
                hasNeedsInputBadge: hasBackgroundNeedsInput
            )
            ZStack {
                ZStack {
                    nativeSplit(layout: layout, headerMetrics: headerMetrics)
                        .id(WindowLayoutPolicy.splitSizingKey(for: geometry.size.width))
                        .transition(.identity)
                        .animation(panelAnimation, value: layout.conversations)
                        .animation(panelAnimation, value: layout.sessionInfo)
                }
                .overlayPreferenceValue(ConversationPaneBoundsKey.self) { bounds in
                    GeometryReader { proxy in
                        let frame = conversationPaneFrame(bounds.map { proxy[$0] }, in: proxy.size, layout: layout)
                        conversationContent(layout: layout, headerMetrics: headerMetrics)
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                    }
                }

                panelOverlays(layout: layout, headerMetrics: headerMetrics)
                    .animation(panelAnimation, value: layout.conversations)
                    .animation(panelAnimation, value: layout.sessionInfo)
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 0) {
                    dragRegion.frame(width: RedEyeMetrics.trafficLightClearance)
                    leadingControls(showAttention: layout.conversations == .collapsed)
                }
                .frame(height: headerMetrics.height)
            }
            .onAppear {
                windowState.windowWidth = geometry.size.width
                windowState.windowHeight = geometry.size.height
            }
            .onChange(of: geometry.size) { _, newSize in
                if windowState.windowWidth != newSize.width {
                    windowState.windowWidth = newSize.width
                }
                if windowState.windowHeight != newSize.height {
                    windowState.windowHeight = newSize.height
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: WindowLayoutPolicy.minimumCenterWidth, minHeight: 320)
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
        .onChange(of: windowState.shortcutsRequest) { KeyboardShortcutsWindowController.shared.show() }
        .onChange(of: windowState.presentation, initial: true) { _, next in
            sheetPresentation.sync(requested: next)
        }
        .background {
            sheetHost
        }
        .task(id: LibraryDiscoveryTask(visible: discoverLibrary, revision: windowState.libraryScanRevision)) {
            guard discoverLibrary else { return }
            await windowState.discoverLibrary()
        }
        .onChange(of: windowState.boundLibraryPaths) { old, new in
            windowState.persistBoundLibraryReferences(new.filter { !old.contains($0) })
        }
    }

    private var panelAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.2)
    }

    private func nativeSplit(layout: WindowLayoutResult, headerMetrics: HeaderChromeMetrics) -> some View {
        HSplitView {
            if layout.conversations == .inline {
                conversationsSidebar
                    .padding(.top, headerMetrics.height)
                    .background(alignment: .top) {
                        dragRegion.frame(height: headerMetrics.height)
                    }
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
                    .ignoresSafeArea(.container, edges: .top)
            }

            Color.clear
                .frame(minWidth: WindowLayoutPolicy.minimumCenterWidth, maxWidth: .infinity, maxHeight: .infinity)
                .anchorPreference(key: ConversationPaneBoundsKey.self, value: .bounds) { $0 }
                .ignoresSafeArea(.container, edges: .top)

            if layout.sessionInfo == .inline {
                sessionInfoInspector
                    .padding(.top, RedEyeMetrics.paperInset)
                    .background(alignment: .top) {
                        dragRegion.frame(height: headerMetrics.height)
                    }
                    .frame(
                        minWidth: AppPreferences.sessionInfoWidthRange.lowerBound,
                        idealWidth: layout.sessionInfoWidth,
                        maxWidth: AppPreferences.sessionInfoWidthRange.upperBound
                    )
                    .background(RedEyeBrand.windowCanvas)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.width
                    } action: { newWidth in
                        guard newWidth > 0 else { return }
                        windowState.updatePanelWidth(panel: .sessionInfo, width: Double(newWidth))
                    }
                    .ignoresSafeArea(.container, edges: .top)
            }
        }
    }

    @ViewBuilder private func panelOverlays(layout: WindowLayoutResult, headerMetrics: HeaderChromeMetrics) -> some View {
        if layout.conversations == .overlay {
            overlayContainer(alignment: .leading) {
                conversationsSidebar
                    .padding(.top, headerMetrics.height)
                    .frame(width: layout.conversationsWidth)
                    .background(.regularMaterial)
                    .overlay(alignment: .trailing) {
                        Rectangle()
                            .fill(RedEyeBrand.subtleBorder)
                            .frame(width: 1)
                            .ignoresSafeArea()
                    }
            } onDismiss: {
                windowState.dismissOverlay(.conversations)
            }
            .transition(reduceMotion ? .identity : .opacity)
        }

        if layout.sessionInfo == .overlay {
            overlayContainer(alignment: .trailing) {
                sessionInfoInspector
                    .frame(width: layout.sessionInfoWidth)
                    .background(RedEyeBrand.windowCanvas)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(RedEyeBrand.subtleBorder)
                            .frame(width: 1)
                    }
            } onDismiss: {
                windowState.dismissOverlay(.sessionInfo)
            }
            .padding(.top, headerMetrics.height)
            .transition(reduceMotion ? .identity : .opacity)
        }
    }

    private func leadingControls(showAttention: Bool) -> some View {
        let needsInputCount = showAttention ? windowState.backgroundNeedsInput.count : 0
        return HStack(spacing: RedEyeMetrics.chromeControlSpacing) {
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

    private func conversationPaneFrame(_ measured: CGRect?, in size: CGSize, layout: WindowLayoutResult) -> CGRect {
        let divider = WindowLayoutPolicy.splitDividerWidth
        let leading = layout.conversations == .inline ? layout.conversationsWidth + divider : 0
        let trailing = layout.sessionInfo == .inline ? layout.sessionInfoWidth + divider : 0
        let windowBounds = CGRect(origin: .zero, size: size)
        if leading == 0, trailing == 0 { return windowBounds }
        if let measured, windowBounds.contains(measured), measured.height == size.height,
           (measured.minX > 0) == (leading > 0), (measured.maxX < size.width) == (trailing > 0) {
            return measured
        }
        return CGRect(x: leading, y: 0, width: max(0, size.width - leading - trailing), height: size.height)
    }

    private func conversationContent(
        layout: WindowLayoutResult,
        headerMetrics: HeaderChromeMetrics
    ) -> some View {
        VStack(spacing: 0) {
            conversationHeader(layout: layout, headerMetrics: headerMetrics)
            ConversationWorkspaceView(windowState: windowState)
        }
        .padding(.top, headerMetrics.topOffset)
        .background(RedEyeBrand.windowCanvas)
    }

    private func conversationHeader(
        layout: WindowLayoutResult,
        headerMetrics: HeaderChromeMetrics
    ) -> some View {
        HStack(spacing: 8) {
            Text(windowState.selectedConversationTitle)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)

            if let path = windowState.selectedWorkspacePath {
                workspacePill(path: path)
                    .layoutPriority(1)
            }

            Spacer(minLength: 0)

            HStack(spacing: 4) {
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
            .fixedSize()
            .layoutPriority(2)
        }
        .padding(.leading, headerMetrics.leadingClearance + 16)
        .animation(panelAnimation, value: layout.conversations)
        .padding(.trailing, 12)
        .frame(height: headerMetrics.height)
        .background { dragRegion }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(RedEyeBrand.hairline)
                .frame(height: 1 / displayScale)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func workspacePill(path: String) -> some View {
        let folderName = workspaceDisplayName(for: path)
        return Button {
            windowState.revealInspector(.workspace)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "folder")
                    .font(.system(size: 10, weight: .medium))
                let folderLabel = Text(verbatim: folderName)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 200)
                ViewThatFits(in: .horizontal) {
                    folderLabel.fixedSize(horizontal: true, vertical: false)
                    folderLabel
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(RedEyeBrand.subtleSurface, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Workspace: \(path)")
        .help(path)
    }

    private func workspaceDisplayName(for path: String) -> String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        if !name.isEmpty, name != "/" {
            return name
        }
        return NSString(string: path).abbreviatingWithTildeInPath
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

    private var sheetHost: AnyView {
        if sheetPresentation.isHostMounted {
            return AnyView(WindowSheetHost(windowState: windowState, sheetPresentation: sheetPresentation))
        }
        return AnyView(EmptyView())
    }

    private var conversationsSidebar: AnyView {
        if windowState.hasPresentedComposer {
            return AnyView(ConversationsSidebarView(windowState: windowState))
        }
        return AnyView(Color.clear)
    }

    private var sessionInfoInspector: AnyView {
        if windowState.hasPresentedComposer {
            return AnyView(SessionInfoInspectorView(windowState: windowState))
        }
        return AnyView(Color.clear)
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

@MainActor
@Observable
final class WindowSheetPresentation {
    private(set) var isHostMounted = false
    private(set) var presented: WindowPresentation?

    func sync(requested: WindowPresentation?) {
        if requested != nil {
            isHostMounted = true
        }
        presented = requested
    }

    func sheetDidChange(_ next: WindowPresentation?, windowState: WindowState) {
        let previous = presented
        presented = next
        if next == nil, let previous, windowState.presentation == previous {
            windowState.presentation = nil
        } else if let next {
            windowState.presentation = next
        }
    }

    func handleDismiss(requested: WindowPresentation?) {
        if requested == nil {
            presented = nil
            isHostMounted = false
        }
    }
}

private struct WindowSheetHost: View {
    let windowState: WindowState
    @Bindable var sheetPresentation: WindowSheetPresentation
    @State private var presentedItem: WindowPresentation?

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: sheetPresentation.presented, initial: true) { _, next in
                presentedItem = next
            }
            .sheet(item: sheetBinding) {
                sheetPresentation.handleDismiss(requested: windowState.presentation)
            } content: { presentation in
                WindowSheet(window: windowState, presentation: presentation, session: windowState.session)
                    .id(presentation)
            }
    }

    private var sheetBinding: Binding<WindowPresentation?> {
        Binding(
            get: { presentedItem },
            set: { next in
                presentedItem = next
                sheetPresentation.sheetDidChange(next, windowState: windowState)
            }
        )
    }
}
