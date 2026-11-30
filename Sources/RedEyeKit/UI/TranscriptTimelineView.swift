import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct TranscriptTimelineView: View {
    enum DisplayMode: Equatable {
        case loading
        case empty
        case timeline
    }

    let session: SessionCoordinator
    @Bindable var window: WindowState
    let insertStarter: (ComposerStarter) -> Void

    static func displayMode(for state: SessionTranscript, isReconcilingHistory: Bool) -> DisplayMode {
        if state.rows.isEmpty && state.tools.isEmpty && !state.historyTruncated && state.directShellCommandId == nil {
            return isReconcilingHistory ? .loading : .empty
        }
        return .timeline
    }

    @ViewBuilder
    var body: some View {
        let state = session.transcript
        switch Self.displayMode(for: state, isReconcilingHistory: session.controls.isReconcilingHistory) {
        case .loading:
            AnyView(
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Loading conversation")
            )
        case .empty:
            EmptyConversationView(
                window: window,
                directory: session.librarySummary.directory ?? session.controls.workingDirectory,
                insertStarter: insertStarter
            )
        case .timeline:
            AnyView(
                RichTranscriptView(
                    state: state,
                    query: window.transcriptSearchQuery,
                    reading: window.transcriptReading,
                    showThinking: window.showThinking,
                    navigation: window.transcriptNavigation,
                    selection: $window.transcriptSelection,
                    inspect: { window.presentation = .transcriptOutput }
                )
            )
        }
    }
}

private struct RichTranscriptView: View {
    private typealias Target = TranscriptReadingState.Target

    let state: SessionTranscript
    let query: String
    let reading: TranscriptReadingState
    let showThinking: Bool
    let navigation: TranscriptNavigation?
    @Binding var selection: TimelineRowIdentity?
    let inspect: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(idType: Target.self)
    @State private var followsTail = true
    @State private var userScrolling = false
    @State private var viewport = TranscriptViewport()

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.height > 0 {
                timeline(state, rows: state.rows)
            }
        }
    }

    private func timeline(_ state: SessionTranscript, rows: [TimelineRow]) -> some View {
        let projection = ToolProjection(rows: rows, tools: state.tools)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if state.historyTruncated {
                        TimelineNoticeBanner(
                            title: "Older History Unavailable",
                            text: "This history exceeds the RPC record limit. Open the session in Pi to see the complete history."
                        )
                        .id(Target.historyNotice)
                    }
                    ForEach(rows) { row in
                        if !projection.isJoinedResult(row), state.rowMatches(row, query: query, projection: projection) {
                            let tools = projection.cards(for: row)
                            let resultCard = projection.resultCard(for: row)
                            TranscriptRowView(row: row, tools: tools, resultCard: resultCard, showThinking: showThinking, reading: reading)
                                .equatable()
                                .id(Target.row(row.id))
                                .background(selection == row.id ? RedEyeBrand.accent.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 10))
                                .simultaneousGesture(TapGesture().onEnded { selection = row.id })
                                .contextMenu {
                                    Button("Copy Message") { copyToPasteboard(row.copyableText) }
                                    Button("Inspect Output…") {
                                        selection = row.id
                                        inspect()
                                    }
                                }
                        }
                    }
                    ForEach(projection.standalone) { tool in
                        ToolStepCardView(card: tool, reading: reading)
                            .equatable()
                            .id(Target.tool(tool.id))
                    }
                    if state.directShellCommandId != nil {
                        ShellExecutionCardView(
                            command: "",
                            output: state.directShellOutput,
                            exitCode: nil,
                            cancelled: false,
                            truncated: false,
                            excludeFromContext: false,
                            isRunning: true
                        )
                        .frame(maxWidth: 720, alignment: .leading)
                        .id(Target.shell)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Target.bottom)
                }
                .scrollTargetLayout()
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .padding(16)
            }
            .defaultScrollAnchor(query.isEmpty && reading.anchor != nil ? nil : .bottom, for: .initialOffset)
            .scrollPosition($position, anchor: .top)
            .onChange(of: navigation) {
                guard let navigation else { return }
                navigate(navigation.destination, state: state, rows: rows, projection: projection, proxy: proxy)
            }
            .onAppear {
                viewport.firstVisible = nil
                if let anchor = reading.anchor, query.isEmpty {
                    restore(anchor)
                } else if followsTail {
                    proxy.scrollTo(Target.bottom, anchor: .bottom)
                }
            }
            .onChange(of: query) {
                viewport.restoringTarget = nil
                if query.isEmpty, let anchor = reading.anchor {
                    restore(anchor)
                }
            }
            .onChange(of: rows.last?.id) {
                guard !rows.isEmpty, followsTail, !userScrolling else { return }
                proxy.scrollTo(Target.bottom, anchor: .bottom)
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .idle, userScrolling {
                    userScrolling = false
                    remember(ScrollExtent(context.geometry))
                } else if phase == .interacting || phase == .decelerating {
                    userScrolling = true
                    viewport.restoringTarget = nil
                }
            }
            .onScrollTargetVisibilityChange(idType: Target.self, threshold: 0.01) { ids in
                guard let first = ids.first(where: { $0 != .bottom }) else { return }
                if let restoring = viewport.restoringTarget {
                    guard ids.contains(restoring) else { return }
                    viewport.restoringTarget = nil
                } else if !followsTail, ids.contains(.bottom),
                          let previous = viewport.firstVisible, previous != first {
                    resumeFollowing()
                }
                viewport.firstVisible = first
                if query.isEmpty, !followsTail { reading.anchor = first }
            }
            .onScrollGeometryChange(for: ScrollExtent.self, of: ScrollExtent.init) { old, new in
                if old.size.width != new.size.width, !followsTail, !userScrolling,
                   query.isEmpty, let anchor = reading.anchor {
                    if position.viewID(type: Target.self) != anchor { restore(anchor) }
                } else if old.size == new.size, viewport.restoringTarget == nil, old.top != new.top,
                          userScrolling || (!followsTail && new.isNearBottom && new.top > old.top)
                            || (old.height == new.height && (old.isNearBottom || !followsTail)) {
                    remember(new)
                } else if old.height != new.height || old.size != new.size {
                    if followsTail, !userScrolling { proxy.scrollTo(Target.bottom, anchor: .bottom) }
                }
            }
            .overlay(alignment: .bottom) {
                ZStack {
                    if !followsTail {
                        Button { jumpToLatest(proxy) } label: {
                            Label("Jump to Latest", systemImage: "arrow.down")
                                .font(.callout.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay {
                                    Capsule().strokeBorder(RedEyeBrand.hairline, lineWidth: 1)
                                }
                                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 12)
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: followsTail)
            }
        }
    }

    private func restore(_ anchor: Target) {
        followsTail = false
        viewport.restoringTarget = viewport.firstVisible == anchor ? nil : anchor
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            position.scrollTo(id: anchor, anchor: .top)
        }
    }

    private func remember(_ extent: ScrollExtent) {
        if extent.isNearBottom {
            resumeFollowing()
        } else {
            if followsTail { followsTail = false }
            if query.isEmpty { reading.anchor = viewport.firstVisible }
        }
    }

    private func resumeFollowing() {
        if !followsTail {
            followsTail = true
            position = ScrollPosition(idType: Target.self)
        }
        viewport.restoringTarget = nil
        if query.isEmpty { reading.anchor = nil }
    }

    private func jumpToLatest(_ proxy: ScrollViewProxy) {
        resumeFollowing()
        if reduceMotion {
            proxy.scrollTo(Target.bottom, anchor: .bottom)
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(Target.bottom, anchor: .bottom)
            }
        }
    }

    private func navigate(_ destination: TranscriptDestination, state: SessionTranscript, rows: [TimelineRow], projection: ToolProjection, proxy: ScrollViewProxy) {
        if destination == .latest {
            jumpToLatest(proxy)
            return
        }
        let promptsOnly = destination == .nextPrompt || destination == .previousPrompt
        let backward = destination == .previousPrompt || destination == .previousMatch
        let currentIndex = rows.firstIndex { Target.row($0.id) == viewport.firstVisible }
        let matching = rows.indices.filter { index in
            let row = rows[index]
            if promptsOnly && row.role != .user { return false }
            return !projection.isJoinedResult(row) && state.rowMatches(row, query: query, projection: projection)
        }
        let target: Int?
        if backward { target = matching.last { $0 < (currentIndex ?? rows.count) } ?? matching.last }
        else { target = matching.first { $0 > (currentIndex ?? -1) } ?? matching.first }
        guard let target else { return }
        let anchor = Target.row(rows[target].id)
        if query.isEmpty { reading.anchor = anchor }
        restore(anchor)
    }
}

extension TimelineRow {
    var copyableText: String {
        switch content {
        case let .user(blocks), let .assistant(blocks, _, _, _), let .toolResult(_, _, blocks, _, _, _):
            blockText(blocks)
        case let .bashExecution(command, output, _, _, _, _):
            "\(command)\n\(output)"
        case let .system(text), let .custom(_, text, _), let .branchSummary(text, _),
             let .compactionSummary(text, _), let .errorBanner(text, _):
            text
        }
    }
}

private struct ScrollExtent: Equatable {
    let height: CGFloat
    let top: CGFloat
    let size: CGSize

    init(_ geometry: ScrollGeometry) {
        height = geometry.contentSize.height
        top = geometry.visibleRect.minY
        size = geometry.containerSize
    }

    var isNearBottom: Bool { height - top - size.height <= 36 }
}

private final class TranscriptViewport {
    var firstVisible: TranscriptReadingState.Target?
    var restoringTarget: TranscriptReadingState.Target?
}

enum ToolLogTarget {
    static func label(arguments: JSONValue?, fallback: String) -> String {
        let value: JSONValue?
        if let arguments {
            value = arguments
        } else if fallback.hasPrefix("{") {
            value = try? JSONDecoder().decode(JSONValue.self, from: Data(fallback.utf8))
        } else {
            return fallback
        }
        for key in ["path", "file_path", "command", "pattern", "query", "url"] {
            if let target = value?[key]?.stringValue, !target.isEmpty {
                return target
            }
        }
        if value?.objectValue?.isEmpty == true { return "" }
        return value?.stringValue ?? fallback
    }
}

private enum ToolHierarchy {
    static func isNested(_ item: ToolCallItem) -> Bool {
        guard let parent = item.parentToolCallId else { return false }
        return !parent.isEmpty
    }

    static func rootParentId(
        for item: ToolCallItem,
        tools: [String: ToolCallItem],
        topLevelIds: Set<String>
    ) -> String? {
        guard var currentParentId = item.parentToolCallId, !currentParentId.isEmpty else {
            return nil
        }
        var visited: Set<String> = [item.toolCallId]
        while true {
            if topLevelIds.contains(currentParentId) {
                return currentParentId
            }
            guard visited.insert(currentParentId).inserted else {
                return nil
            }
            guard let parentItem = tools[currentParentId] else {
                return nil
            }
            guard let nextParentId = parentItem.parentToolCallId, !nextParentId.isEmpty else {
                return currentParentId
            }
            currentParentId = nextParentId
        }
    }

    static func groupNestedTools(
        tools: [String: ToolCallItem],
        topLevelIds: Set<String>
    ) -> [String: [ToolCallItem]] {
        var grouped: [String: [ToolCallItem]] = [:]
        for item in tools.values where isNested(item) && !topLevelIds.contains(item.toolCallId) {
            guard let rootId = rootParentId(for: item, tools: tools, topLevelIds: topLevelIds) else {
                continue
            }
            grouped[rootId, default: []].append(item)
        }
        for key in grouped.keys {
            grouped[key]?.sort { ($0.sequence, $0.toolCallId) < ($1.sequence, $1.toolCallId) }
        }
        return grouped
    }
}

struct ToolProjection {
    let tools: [String: ToolCallItem]
    var attached = Set<String>()
    var results: [String: TimelineRowContent] = [:]
    var nestedToolsByParent: [String: [ToolCallItem]] = [:]

    init(rows: [TimelineRow], tools: [String: ToolCallItem]) {
        self.tools = tools
        for row in rows {
            switch row.content {
            case let .assistant(blocks, _, _, _):
                for case let .toolCall(_, id, _, _, _) in blocks where !id.isEmpty {
                    attached.insert(id)
                }
            case let .toolResult(id, _, _, _, _, _) where !id.isEmpty:
                results[id] = row.content
            default:
                break
            }
        }
        let topLevelIds = attached.union(results.keys)
        nestedToolsByParent = ToolHierarchy.groupNestedTools(tools: tools, topLevelIds: topLevelIds)
    }

    func cards(for row: TimelineRow) -> [String: ToolCardModel] {
        guard case let .assistant(blocks, _, _, _) = row.content else { return [:] }
        var cards: [String: ToolCardModel] = [:]
        for case let .toolCall(blockID, id, name, arguments, value) in blocks {
            cards[blockID] = card(key: blockID, callID: id, name: name, arguments: arguments, value: value)
        }
        return cards
    }

    func resultCard(for row: TimelineRow) -> ToolCardModel? {
        guard case let .toolResult(id, name, content, failed, _, nestedCalls) = row.content,
              !isJoinedResult(row) else {
            return nil
        }
        guard !id.isEmpty else {
            return Self.fallbackResultCard(
                id: id,
                name: name,
                content: content,
                isError: failed,
                nestedCalls: nestedCalls
            )
        }
        return card(key: id, callID: id, name: name, arguments: "")
    }

    func isJoinedResult(_ row: TimelineRow) -> Bool {
        guard case let .toolResult(id, _, _, _, _, _) = row.content else { return false }
        return attached.contains(id)
    }

    var standalone: [ToolCardModel] {
        tools.values
            .filter { !attached.contains($0.id) && results[$0.id] == nil && !ToolHierarchy.isNested($0) }
            .sorted { ($0.sequence, $0.toolCallId) < ($1.sequence, $1.toolCallId) }
            .map { card(key: $0.id, callID: $0.id, name: $0.toolName, arguments: $0.argsSummary, value: $0.arguments) }
    }

    private func card(key: String, callID: String, name: String, arguments: String, value: JSONValue? = nil) -> ToolCardModel {
        let live = tools[callID]
        let title = name.isEmpty ? (live?.toolName ?? "Tool") : name
        let details = arguments.isEmpty ? (live?.argsSummary ?? "") : arguments
        let resolvedValue = value ?? live?.arguments
        let target = ToolLogTarget.label(arguments: resolvedValue, fallback: details)
        let presentation = ToolStepPresentation.build(toolName: title, arguments: resolvedValue, argumentsText: details)
        if case let .toolResult(_, _, content, failed, _, persistedNested) = results[callID] {
            return ToolCardModel(
                id: key,
                name: title,
                target: target,
                arguments: details,
                output: "",
                result: content,
                status: failed ? .failed : .finished,
                presentation: presentation,
                nestedCalls: mergedNestedCalls(for: callID, persisted: persistedNested),
                nestedCallsTruncated: persistedNested?.complete == false
            )
        }
        return ToolCardModel(
            id: key,
            name: title,
            target: target,
            arguments: details,
            output: live?.output ?? "",
            result: nil,
            status: status(of: live),
            presentation: presentation,
            nestedCalls: mergedNestedCalls(for: callID, persisted: nil),
            nestedCallsTruncated: false
        )
    }

    private func mergedNestedCalls(for callID: String, persisted: NestedToolCalls?) -> [ToolCardModel] {
        let persistedCalls = persisted?.calls ?? []
        let liveCalls = nestedToolsByParent[callID] ?? []
        var liveById: [String: ToolCallItem] = [:]
        liveById.reserveCapacity(liveCalls.count)
        for item in liveCalls {
            liveById[item.toolCallId] = item
        }

        var cards: [ToolCardModel] = []
        cards.reserveCapacity(persistedCalls.count + liveCalls.count)
        var seenIds = Set<String>()

        for record in persistedCalls {
            guard seenIds.insert(record.id).inserted else { continue }
            if let live = liveById[record.id] {
                cards.append(mergedNestedCard(persisted: record, live: live))
            } else {
                cards.append(Self.nestedCard(from: record))
            }
        }

        for item in liveCalls {
            guard seenIds.insert(item.toolCallId).inserted else { continue }
            cards.append(nestedCard(from: item))
        }

        return cards
    }

    private func mergedNestedCard(persisted: NestedToolCallRecord, live: ToolCallItem) -> ToolCardModel {
        if live.isActive {
            let resolvedArgs = live.arguments ?? persisted.arguments
            let resolvedDetails = live.argsSummary.isEmpty ? persisted.argumentsText : live.argsSummary
            let title = live.toolName.isEmpty ? (persisted.name.isEmpty ? "Tool" : persisted.name) : live.toolName
            return Self.buildNestedCard(
                id: live.toolCallId,
                title: title,
                arguments: resolvedArgs,
                argumentsText: resolvedDetails,
                output: live.output,
                status: status(of: live)
            )
        }

        let title = persisted.name.isEmpty ? (live.toolName.isEmpty ? "Tool" : live.toolName) : persisted.name
        let resolvedArgs = persisted.arguments ?? live.arguments
        let resolvedDetails = persisted.argumentsText.isEmpty ? live.argsSummary : persisted.argumentsText
        let resolvedOutput: String
        if persisted.status == .error {
            resolvedOutput = persisted.error ?? live.output
        } else {
            resolvedOutput = live.output.isEmpty ? (persisted.error ?? "") : live.output
        }
        return Self.buildNestedCard(
            id: persisted.id,
            title: title,
            arguments: resolvedArgs,
            argumentsText: resolvedDetails,
            output: resolvedOutput,
            status: Self.nestedStatus(persisted.status)
        )
    }

    static func fallbackResultCard(
        id: String,
        name: String,
        content: [ContentBlock],
        isError: Bool,
        nestedCalls: NestedToolCalls?
    ) -> ToolCardModel {
        let title = name.isEmpty ? "Tool" : name
        return ToolCardModel(
            id: id,
            name: title,
            target: "",
            arguments: "",
            output: "",
            result: content,
            status: isError ? .failed : .finished,
            presentation: ToolStepPresentation.build(toolName: title, arguments: nil, argumentsText: ""),
            nestedCalls: (nestedCalls?.calls ?? []).map(nestedCard(from:)),
            nestedCallsTruncated: nestedCalls?.complete == false
        )
    }

    private static func nestedCard(from record: NestedToolCallRecord) -> ToolCardModel {
        let title = record.name.isEmpty ? "Tool" : record.name
        return buildNestedCard(
            id: record.id,
            title: title,
            arguments: record.arguments,
            argumentsText: record.argumentsText,
            output: record.error ?? "",
            status: nestedStatus(record.status)
        )
    }

    private func nestedCard(from item: ToolCallItem) -> ToolCardModel {
        let title = item.toolName.isEmpty ? "Tool" : item.toolName
        return Self.buildNestedCard(
            id: item.toolCallId,
            title: title,
            arguments: item.arguments,
            argumentsText: item.argsSummary,
            output: item.output,
            status: status(of: item)
        )
    }

    private static func buildNestedCard(
        id: String,
        title: String,
        arguments: JSONValue?,
        argumentsText: String,
        output: String,
        status: ToolStepStatus
    ) -> ToolCardModel {
        let target = ToolLogTarget.label(arguments: arguments, fallback: argumentsText)
        let presentation = ToolStepPresentation.build(toolName: title, arguments: arguments, argumentsText: argumentsText)
        return ToolCardModel(
            id: id,
            name: title,
            target: target,
            arguments: argumentsText,
            output: output,
            result: nil,
            status: status,
            presentation: presentation
        )
    }

    private static func nestedStatus(_ status: NestedToolCallStatus) -> ToolStepStatus {
        switch status {
        case .ok: .finished
        case .error: .failed
        case .unfinished: .requested
        }
    }

    private func status(of live: ToolCallItem?) -> ToolStepStatus {
        guard let live else { return .requested }
        if live.isError { return .failed }
        return live.isActive ? .active : .finished
    }
}

private struct TranscriptRowView: View, Equatable {
    let row: TimelineRow
    let tools: [String: ToolCardModel]
    let resultCard: ToolCardModel?
    let showThinking: Bool
    let reading: TranscriptReadingState

    var body: some View {
        switch row.content {
        case let .user(blocks):
            TurnContainerView(title: "You", copyText: row.copyableText, isUserTurn: true) {
                turnBlocks(blocks: blocks, streaming: false)
            }
        case let .assistant(blocks, streaming, stopReason, error):
            VStack(alignment: .leading, spacing: 10) {
                TurnContainerView(
                    title: "Assistant",
                    copyText: streaming ? "" : row.copyableText,
                    isUserTurn: false
                ) {
                    turnBlocks(blocks: blocks, streaming: streaming)
                }
                if let error {
                    TimelineNoticeBanner(title: "Assistant Error", text: error, failed: true)
                        .frame(maxWidth: 720, alignment: .leading)
                } else if stopReason == "aborted" {
                    StoppedPillView(message: "")
                        .frame(maxWidth: 720, alignment: .leading)
                }
            }
        case let .toolResult(id, name, content, failed, _, nestedCalls):
            ToolStepCardView(
                card: resultCard ?? ToolProjection.fallbackResultCard(
                    id: id,
                    name: name,
                    content: content,
                    isError: failed,
                    nestedCalls: nestedCalls
                ),
                reading: reading
            )
            .frame(maxWidth: 720, alignment: .leading)
        case let .bashExecution(command, output, exitCode, cancelled, truncated, excluded):
            ShellExecutionCardView(
                command: command,
                output: output,
                exitCode: exitCode,
                cancelled: cancelled,
                truncated: truncated,
                excludeFromContext: excluded,
                isRunning: false
            )
            .frame(maxWidth: 720, alignment: .leading)
        case let .system(text):
            TimelineNoticeBanner(title: "System", text: text)
                .frame(maxWidth: 720, alignment: .leading)
        case let .custom(type, text, _):
            TimelineNoticeBanner(title: ToolStepPresentation.humanizeIdentifier(type), text: text)
                .frame(maxWidth: 720, alignment: .leading)
        case let .branchSummary(text, _):
            EditorialSummaryDivider(title: "Branched from earlier message", summary: text, row: row.id, reading: reading)
                .frame(maxWidth: 720, alignment: .leading)
        case let .compactionSummary(text, _):
            EditorialSummaryDivider(title: "Earlier conversation summarized", summary: text, row: row.id, reading: reading)
                .frame(maxWidth: 720, alignment: .leading)
        case let .errorBanner(message, aborted):
            if aborted {
                StoppedPillView(message: message)
                    .frame(maxWidth: 720, alignment: .leading)
            } else {
                TimelineNoticeBanner(title: "Error", text: message, failed: true)
                    .frame(maxWidth: 720, alignment: .leading)
            }
        }
    }

    private func turnBlocks(blocks: [ContentBlock], streaming: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.filter { block in
                if case .thinking = block { return showThinking }
                return true
            }) { block in
                if let card = tools[block.id] {
                    ToolStepCardView(card: card, reading: reading)
                        .equatable()
                        .frame(maxWidth: 720, alignment: .leading)
                } else {
                    TranscriptBlockView(block: block, streaming: streaming, reading: reading).equatable()
                }
            }
        }
    }
}

private struct TurnContainerView<Content: View>: View {
    let title: String
    let copyText: String
    let isUserTurn: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var copied = false

    private var canShowCopy: Bool {
        !copyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, isUserTurn ? 14 : 0)
            .padding(.vertical, isUserTurn ? 12 : 2)
            .background(isUserTurn ? RedEyeBrand.subtleSurface : .clear, in: RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .topTrailing) {
                if canShowCopy {
                    Button {
                        copyToPasteboard(copyText)
                        if reduceMotion {
                            copied = true
                        } else {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                copied = true
                            }
                        }
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(copied ? RedEyeBrand.working : .secondary)
                            .frame(width: 24, height: 24)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                            .overlay {
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(RedEyeBrand.hairline, lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .padding(isUserTurn ? 6 : 2)
                    .opacity(isHovered || copied ? 1 : 0)
                    .allowsHitTesting(isHovered || copied)
                    .accessibilityLabel(copied ? "Copied message" : "Copy message")
                    .help(copied ? "Copied" : "Copy message")
                }
            }
            .onHover { hovering in
                if reduceMotion {
                    isHovered = hovering
                } else {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isHovered = hovering
                    }
                }
            }
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled {
                    copied = false
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
    }
}

private struct TranscriptBlockView: View, Equatable {
    let block: ContentBlock
    let streaming: Bool
    let reading: TranscriptReadingState

    var body: some View {
        switch block {
        case let .text(_, text):
            MarkdownBlockView(text: text, isStreaming: streaming).equatable()
        case let .thinking(id, thinking):
            ThinkingDisclosureView(id: id, thinking: thinking, isStreaming: streaming, reading: reading)
        case let .image(_, data, mimeType):
            BoundedImagePreview(data: data, mimeType: mimeType)
        case .toolCall:
            EmptyView()
        }
    }
}

private struct ThinkingDisclosureView: View {
    let id: String
    let thinking: String
    let isStreaming: Bool
    let reading: TranscriptReadingState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    private var isExpanded: Bool { reading.expandedThoughts.contains(id) }

    private var label: String {
        isStreaming ? "Thinking…" : "Thought"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if reduceMotion {
                    reading.toggleThought(id)
                } else {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        reading.toggleThought(id)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 9)
                    Text(label)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isStreaming ? "Thinking in progress" : "Thought")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                Text(verbatim: thinking)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .padding(.leading, 12)
                    .padding(.vertical, 2)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(RedEyeBrand.hairline)
                            .frame(width: max(1.5, 2 / displayScale))
                    }
                    .padding(.leading, 3)
                    .frame(maxWidth: 720, alignment: .leading)
            }
        }
    }
}

private struct EditorialSummaryDivider: View {
    let title: String
    let summary: String
    let row: TimelineRowIdentity
    let reading: TranscriptReadingState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isExpanded: Bool { reading.expandedSummaries.contains(row) }

    private var hasSummary: Bool {
        !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(RedEyeBrand.hairline)
                    .frame(height: 1)

                if hasSummary {
                    Button {
                        if reduceMotion {
                            reading.toggleSummary(row)
                        } else {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                reading.toggleSummary(row)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(title)
                                .font(.caption.weight(.medium))
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(RedEyeBrand.subtleSurface, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title)
                    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                } else {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                }

                Rectangle()
                    .fill(RedEyeBrand.hairline)
                    .frame(height: 1)
            }

            if isExpanded, hasSummary {
                MarkdownBlockView(text: summary, isStreaming: false)
                    .equatable()
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RedEyeBrand.subtleSurface, in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(RedEyeBrand.hairline, lineWidth: 1)
                    }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct StoppedPillView: View {
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "stop.circle")
                        .font(.system(size: 11))
                    Text("Stopped")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(RedEyeBrand.subtleSurface, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(RedEyeBrand.hairline, lineWidth: 1)
                }
            }
            if !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }
}

private struct ShellExecutionCardView: View {
    let command: String
    let output: String
    let exitCode: Int?
    let cancelled: Bool
    let truncated: Bool
    let excludeFromContext: Bool
    let isRunning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false

    private var hasNonZeroExit: Bool {
        if let exitCode, exitCode != 0 { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "terminal")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(hasNonZeroExit || cancelled ? RedEyeBrand.accent : .secondary)
                    .accessibilityHidden(true)

                Text(isRunning ? "Running command…" : (command.isEmpty ? "Shell" : command))
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)

                if let exitCode, exitCode != 0 {
                    shellBadge("Exit \(exitCode)", highlighted: true)
                }
                if cancelled {
                    shellBadge("Cancelled", highlighted: true)
                }
                if truncated {
                    shellBadge("Truncated", highlighted: false)
                }
                if excludeFromContext {
                    shellBadge("Not sent to model", highlighted: false)
                }
                if !command.isEmpty {
                    Button {
                        copyToPasteboard(command)
                        if reduceMotion {
                            copied = true
                        } else {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                copied = true
                            }
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(copied ? RedEyeBrand.working : .secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(copied ? "Copied command" : "Copy command")
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)

            if !output.isEmpty {
                Rectangle()
                    .fill(RedEyeBrand.hairline)
                    .frame(height: 1)

                ScrollView(.horizontal) {
                    Text(verbatim: output)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .textSelection(.enabled)
                }
            }
        }
        .background(RedEyeBrand.subtleSurface, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(RedEyeBrand.hairline, lineWidth: 1)
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled {
                copied = false
            }
        }
    }

    private func shellBadge(_ text: String, highlighted: Bool) -> some View {
        Text(verbatim: text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(highlighted ? RedEyeBrand.accent : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                highlighted ? RedEyeBrand.accent.opacity(0.10) : RedEyeBrand.canvasSurface.opacity(0.6),
                in: Capsule()
            )
    }
}

private struct TimelineNoticeBanner: View {
    let title: String
    let text: String
    var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
                .font(.callout.weight(.medium))
                .foregroundStyle(failed ? RedEyeBrand.accent : .secondary)
            if !text.isEmpty {
                Text(verbatim: text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(failed ? .primary : .secondary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(failed ? RedEyeBrand.accent.opacity(0.06) : RedEyeBrand.subtleSurface, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(failed ? RedEyeBrand.accent.opacity(0.25) : RedEyeBrand.hairline, lineWidth: 1)
        }
    }
}

private struct BoundedImagePreview: View {
    let data: String
    let mimeType: String
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 480, maxHeight: 280)
                    .accessibilityLabel("Attached image")
            } else {
                Label("Image Preview Unavailable", systemImage: "photo")
            }
        }
        .task {
            guard ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(mimeType),
                  data.utf8.count <= 8 * 1024 * 1024,
                  let bytes = Data(base64Encoded: data),
                  let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let identifier = CGImageSourceGetType(source) as String?,
                  let type = UTType(identifier), type.preferredMIMEType == mimeType else { return }
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 960
            ] as CFDictionary)
        }
    }
}

extension SessionTranscript {
    func matchCount(for query: String) -> Int {
        guard !query.isEmpty else { return 0 }
        let projection = ToolProjection(rows: rows, tools: tools)
        return rows.reduce(0) { count, row in
            if projection.isJoinedResult(row) {
                return count
            }
            return count + (rowMatches(row, query: query, projection: projection) ? 1 : 0)
        }
    }

    func rowMatches(_ row: TimelineRow, query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return rowMatches(row, query: query, projection: ToolProjection(rows: rows, tools: tools))
    }

    func rowMatches(_ row: TimelineRow, query: String, projection: ToolProjection) -> Bool {
        guard !query.isEmpty else { return true }
        if row.copyableText.localizedStandardContains(query) {
            return true
        }
        if case let .assistant(blocks, _, _, _) = row.content {
            return blocks.contains { block in
                guard case let .toolCall(_, callID, name, arguments, _) = block else { return false }
                let live = tools[callID]
                let resolvedName = name.isEmpty ? (live?.toolName ?? "") : name
                let resolvedArguments = arguments.isEmpty ? (live?.argsSummary ?? "") : arguments
                let output = live?.output ?? ""
                if resolvedName.localizedStandardContains(query)
                    || resolvedArguments.localizedStandardContains(query)
                    || output.localizedStandardContains(query) {
                    return true
                }
                var persistedNested: NestedToolCalls?
                if case let .toolResult(_, _, content, _, _, nestedCalls) = projection.results[callID] {
                    if blockText(content).localizedStandardContains(query) {
                        return true
                    }
                    persistedNested = nestedCalls
                }
                return nestedMatches(callID: callID, persisted: persistedNested, query: query, projection: projection)
            }
        }
        if case let .toolResult(id, name, _, _, _, nestedCalls) = row.content {
            if name.localizedStandardContains(query) {
                return true
            }
            return nestedMatches(callID: id, persisted: nestedCalls, query: query, projection: projection)
        }
        return false
    }

    private func nestedMatches(
        callID: String,
        persisted: NestedToolCalls?,
        query: String,
        projection: ToolProjection
    ) -> Bool {
        if let persistedCalls = persisted?.calls, persistedCalls.contains(where: { record in
            record.name.localizedStandardContains(query)
                || record.argumentsText.localizedStandardContains(query)
                || (record.error?.localizedStandardContains(query) == true)
        }) {
            return true
        }
        if let liveNested = projection.nestedToolsByParent[callID], liveNested.contains(where: { item in
            item.toolName.localizedStandardContains(query)
                || item.argsSummary.localizedStandardContains(query)
                || item.output.localizedStandardContains(query)
        }) {
            return true
        }
        return false
    }
}

private func blockText(_ blocks: [ContentBlock]) -> String {
    blocks.compactMap { block in
        switch block {
        case let .text(_, text), let .thinking(_, text): text
        case let .toolCall(_, _, name, arguments, _): "\(name) \(arguments)"
        case .image: nil
        }
    }.joined(separator: "\n")
}
