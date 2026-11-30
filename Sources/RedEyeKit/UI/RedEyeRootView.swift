import AppKit
import SwiftUI

public struct RedEyeRootView: View {
    @State private var windowState: WindowState
    @State private var libraryWasActivated = false
    @State private var sheetPresentation = WindowSheetPresentation()
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                HStack(spacing: 0) {
                    if layout.conversations == .inline {
                        conversationsSidebar
                            .padding(.top, headerMetrics.height)
                            .background(alignment: .top) {
                                dragRegion.frame(height: headerMetrics.height)
                            }
                            .frame(width: layout.conversationsWidth)
                            .frame(maxHeight: .infinity)
                            .background {
                                VisualEffectSurface(material: .sidebar, blendingMode: .behindWindow)
                                    .ignoresSafeArea(.container, edges: .top)
                                    .allowsHitTesting(false)
                            }
                            .ignoresSafeArea(.container, edges: .top)

                        SplitResizeDivider(
                            panel: .conversations,
                            width: layout.conversationsWidth,
                            windowWidth: geometry.size.width,
                            oppositeInlineWidth: layout.sessionInfo == .inline ? layout.sessionInfoWidth : 0,
                            windowState: windowState
                        )
                        .ignoresSafeArea(.container, edges: .top)
                        .zIndex(1)
                    }

                    conversationContent(layout: layout, headerMetrics: headerMetrics)
                        .frame(minWidth: WindowLayoutPolicy.minimumCenterWidth, maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea(.container, edges: .top)

                    if layout.sessionInfo == .inline {
                        inlineSessionInfo(
                            layout: layout,
                            headerMetrics: headerMetrics,
                            windowWidth: geometry.size.width
                        )
                        .zIndex(1)
                    }
                }

                if layout.conversations == .overlay || layout.sessionInfo == .overlay {
                    AnyView(
                        panelOverlays(layout: layout, headerMetrics: headerMetrics)
                            .animation(panelAnimation, value: layout.conversations)
                            .animation(panelAnimation, value: layout.sessionInfo)
                    )
                }
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 0) {
                    dragRegion.frame(width: RedEyeMetrics.trafficLightClearance)
                    leadingControls(showAttention: layout.conversations == .collapsed)
                }
                .frame(height: headerMetrics.height)
            }
            .onAppear {
                if windowState.windowWidth != geometry.size.width {
                    windowState.windowWidth = geometry.size.width
                }
                if windowState.windowHeight != geometry.size.height {
                    windowState.windowHeight = geometry.size.height
                }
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
        .navigationTitle(windowState.selectedConversationTitle)
        .onChange(of: appearsActive, initial: true) {
            if appearsActive, windowState.application?.keyWindow !== windowState {
                windowState.application?.keyWindow = windowState
            }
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
        .onChange(of: windowState.settingsRequest) {
            SettingsWindowController.shared.show(application: windowState.application ?? .shared)
        }
        .onChange(of: windowState.shortcutsRequest) { KeyboardShortcutsWindowController.shared.show() }
        .onChange(of: windowState.presentation, initial: true) { _, next in
            sheetPresentation.sync(requested: next)
        }
        .background {
            if sheetPresentation.isHostMounted {
                AnyView(WindowSheetHost(windowState: windowState, sheetPresentation: sheetPresentation))
            }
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
                    AnyView(
                        Circle()
                            .fill(RedEyeBrand.needsInput)
                            .frame(width: 5, height: 5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    )
                }
            }
            .accessibilityAddTraits(windowState.effectiveLayout.conversations != .collapsed ? .isSelected : [])

            chromeButton("New Conversation", symbol: "plus") { windowState.newConversation() }
            if needsInputCount > 0 {
                AnyView(
                    chromeButton(
                        "Needs Input (\(needsInputCount))",
                        symbol: "exclamationmark.bubble",
                        emphasis: RedEyeBrand.needsInput
                    ) {
                        windowState.jumpToNeedsInput()
                    }
                    .help("Jump to the next conversation needing input")
                )
            }
        }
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
                if let activeControls = activeHeaderControls {
                    activeControls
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

    private func workspacePill(path: String) -> AnyView {
        let folderName = workspaceDisplayName(for: path)
        return AnyView(
            Button {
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
        )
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

    private var activeHeaderControls: AnyView? {
        let session = windowState.session
        let controls = session.controls
        let activity = windowState.conversationActivity
        let isInterrupted: Bool = if case .interrupted = controls.runPhase { true } else { false }
        let hasIndicator = !controls.blockingDialogs.isEmpty
            || isInterrupted
            || !activity.isEmpty
            || controls.workerPhase == .starting
            || session.isRunActive
        guard hasIndicator else { return nil }
        return AnyView(
            HStack(spacing: 4) {
                if !controls.blockingDialogs.isEmpty {
                    ConversationStatusSymbol(symbol: "circle.circle", color: RedEyeBrand.needsInput, label: activity)
                } else if isInterrupted {
                    ConversationStatusSymbol(symbol: "exclamationmark.circle.fill", color: RedEyeBrand.accent, label: activity)
                } else if !activity.isEmpty || controls.workerPhase == .starting || session.isRunActive {
                    ConversationStatusSymbol(
                        symbol: "circle.dotted",
                        color: RedEyeBrand.working,
                        label: activity.isEmpty ? "Starting…" : activity
                    )
                }
                if session.isRunActive {
                    chromeButton("Stop Run", symbol: "stop.circle.fill", emphasis: RedEyeBrand.accent) {
                        session.stopRun()
                    }
                    .disabled(!session.canStopRun)
                    .help("Stop active run")
                }
            }
        )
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

    private func inlineSessionInfo(
        layout: WindowLayoutResult,
        headerMetrics: HeaderChromeMetrics,
        windowWidth: Double
    ) -> AnyView {
        AnyView(
            HStack(spacing: 0) {
                SplitResizeDivider(
                    panel: .sessionInfo,
                    width: layout.sessionInfoWidth,
                    windowWidth: windowWidth,
                    oppositeInlineWidth: layout.conversations == .inline ? layout.conversationsWidth : 0,
                    windowState: windowState
                )
                .ignoresSafeArea(.container, edges: .top)
                .zIndex(1)

                sessionInfoInspector
                    .padding(.top, RedEyeMetrics.paperInset)
                    .background(alignment: .top) {
                        dragRegion.frame(height: headerMetrics.height)
                    }
                    .frame(width: layout.sessionInfoWidth)
                    .frame(maxHeight: .infinity)
                    .background(RedEyeBrand.windowCanvas)
                    .ignoresSafeArea(.container, edges: .top)
            }
        )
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
        if requested != nil, !isHostMounted {
            isHostMounted = true
        }
        if presented != requested {
            presented = requested
        }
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

struct SplitResizeDivider: View {
    let panel: PanelKind
    let width: Double
    let windowWidth: Double
    let oppositeInlineWidth: Double
    let windowState: WindowState
    @State private var dragStartWidth: Double?
    @State private var isHovering = false
    @State private var hasPushedCursor = false

    static func targetWidth(
        for panel: PanelKind,
        startWidth: Double,
        horizontalDelta: Double,
        windowWidth: Double,
        oppositeInlineWidth: Double = 0
    ) -> Double {
        let range: ClosedRange<Double>
        let rawWidth: Double
        switch panel {
        case .conversations:
            range = AppPreferences.conversationsWidthRange
            rawWidth = startWidth + horizontalDelta
        case .sessionInfo:
            range = AppPreferences.sessionInfoWidthRange
            rawWidth = startWidth - horizontalDelta
        }
        let effectiveUpperBound: Double
        if windowWidth.isFinite, oppositeInlineWidth.isFinite {
            let oppositeFootprint = oppositeInlineWidth > 0
                ? oppositeInlineWidth + WindowLayoutPolicy.splitDividerWidth
                : 0
            let availableUpperBound = windowWidth
                - WindowLayoutPolicy.minimumCenterWidth
                - WindowLayoutPolicy.splitDividerWidth
                - oppositeFootprint
            effectiveUpperBound = min(range.upperBound, max(range.lowerBound, availableUpperBound))
        } else {
            effectiveUpperBound = range.upperBound
        }
        guard rawWidth.isFinite else {
            guard startWidth.isFinite else { return range.lowerBound }
            return min(max(startWidth, range.lowerBound), effectiveUpperBound)
        }
        return min(max(rawWidth, range.lowerBound), effectiveUpperBound)
    }

    var body: some View {
        Rectangle()
            .fill(RedEyeBrand.subtleBorder)
            .frame(width: WindowLayoutPolicy.splitDividerWidth)
            .frame(maxHeight: .infinity)
            .overlay {
                Color.clear
                    .frame(width: 7)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        isHovering = hovering
                        updateCursor()
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { value in
                                let start = dragStartWidth ?? width
                                if dragStartWidth == nil {
                                    dragStartWidth = start
                                    updateCursor()
                                }
                                let nextWidth = Self.targetWidth(
                                    for: panel,
                                    startWidth: start,
                                    horizontalDelta: value.translation.width,
                                    windowWidth: windowWidth,
                                    oppositeInlineWidth: oppositeInlineWidth
                                )
                                windowState.updatePanelWidth(panel: panel, width: nextWidth)
                            }
                            .onEnded { _ in
                                dragStartWidth = nil
                                updateCursor()
                            }
                    )
            }
            .onDisappear {
                isHovering = false
                dragStartWidth = nil
                updateCursor()
            }
            .accessibilityHidden(true)
    }

    private func updateCursor() {
        let active = isHovering || dragStartWidth != nil
        if active, !hasPushedCursor {
            NSCursor.resizeLeftRight.push()
            hasPushedCursor = true
        } else if !active, hasPushedCursor {
            NSCursor.pop()
            hasPushedCursor = false
        }
    }
}
