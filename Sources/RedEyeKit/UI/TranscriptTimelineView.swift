import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct TranscriptTimelineView: View {
    enum DisplayMode: Equatable {
        case loading
        case empty
        case timeline
    }

    private static let bottomAnchorID = "transcript-bottom-anchor"

    let session: SessionCoordinator
    let query: String
    let restoredOffset: CGFloat?
    let showThinking: Bool
    let toolExpansion: ToolExpansion
    let navigation: TranscriptNavigation?
    @Binding var selection: TimelineRowIdentity?
    let inspect: () -> Void
    let chooseWorkspace: (() -> Void)?
    let saveOffset: (CGFloat?) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var didRestoreOffset = false
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var followsTail = true
    @State private var userScrolling = false

    static func displayMode(for state: SessionTranscript, isReconcilingHistory: Bool) -> DisplayMode {
        if state.rows.isEmpty && state.tools.isEmpty && !state.historyTruncated && state.directShellCommandId == nil {
            return isReconcilingHistory ? .loading : .empty
        }
        return .timeline
    }

    var body: some View {
        let state = session.transcript
        let rows = state.rows
        switch Self.displayMode(for: state, isReconcilingHistory: session.controls.isReconcilingHistory) {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Loading conversation")
        case .empty:
            EmptyConversationView(
                directory: session.librarySummary.directory ?? session.controls.workingDirectory,
                chooseWorkspace: chooseWorkspace
            )
        case .timeline:
            timeline(state, rows: rows)
        }
    }

    private func timeline(_ state: SessionTranscript, rows: [TimelineRow]) -> some View {
        let projection = ToolProjection(rows: rows, tools: state.tools)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if state.historyTruncated {
                        TimelineBanner(title: "Older History Unavailable", text: "This history exceeds the RPC record limit. Open the session in Pi to see the complete history.")
                    }
                    ForEach(rows) { row in
                        let tools = projection.cards(for: row)
                        if !projection.isJoinedResult(row), matches(row, tools: tools) {
                            TranscriptRowView(row: row, tools: tools, showThinking: showThinking, toolExpansion: toolExpansion)
                                .equatable()
                                .id(row.id)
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
                        ToolDisclosureView(card: tool, expansion: toolExpansion)
                            .equatable()
                    }
                    if state.directShellCommandId != nil {
                        TimelineBanner(title: "Running Shell Command", text: state.directShellOutput)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchorID)
                }
                .scrollTargetLayout()
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .padding(16)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .scrollPosition($position)
            .onChange(of: navigation) {
                guard let navigation else { return }
                navigate(navigation.destination, rows: rows, projection: projection)
            }
            .onChange(of: rows.isEmpty, initial: true) {
                if !didRestoreOffset, !rows.isEmpty, let restoredOffset {
                    didRestoreOffset = true
                    followsTail = false
                    position.scrollTo(y: restoredOffset)
                    return
                }
                if !rows.isEmpty, followsTail, restoredOffset == nil {
                    proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                }
            }
            .onChange(of: rows.last?.id) {
                guard !rows.isEmpty, followsTail, !userScrolling else { return }
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .idle, userScrolling {
                    followsTail = Self.isNearBottom(context.geometry)
                    userScrolling = false
                    if query.isEmpty { saveOffset(followsTail ? nil : context.geometry.visibleRect.minY) }
                } else if phase == .interacting || phase == .decelerating {
                    userScrolling = true
                }
            }
            .onScrollGeometryChange(for: ScrollExtent.self) { geometry in
                ScrollExtent(height: geometry.contentSize.height, bottom: geometry.visibleRect.maxY)
            } action: { old, new in
                if old.height != new.height {
                    if followsTail, !userScrolling { position.scrollTo(edge: .bottom) }
                } else if old.bottom != new.bottom, position.isPositionedByUser {
                    followsTail = new.height - new.bottom <= 36
                }
            }
            .overlay(alignment: .bottom) {
                if !followsTail {
                    Button {
                        jumpToLatest()
                    } label: {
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

    private func jumpToLatest() {
        followsTail = true
        if query.isEmpty { saveOffset(nil) }
        if reduceMotion {
            position.scrollTo(edge: .bottom)
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                position.scrollTo(edge: .bottom)
            }
        }
    }

    private func navigate(_ destination: TranscriptDestination, rows: [TimelineRow], projection: ToolProjection) {
        if destination == .latest {
            jumpToLatest()
            return
        }
        let promptsOnly = destination == .nextPrompt || destination == .previousPrompt
        let backward = destination == .previousPrompt || destination == .previousMatch
        let current = position.viewID(type: TimelineRowIdentity.self)
        let currentIndex = current.flatMap { anchor in rows.firstIndex { $0.id == anchor } }
        let matching = rows.indices.filter { index in
            let row = rows[index]
            if promptsOnly && row.role != .user { return false }
            return !projection.isJoinedResult(row) && matches(row, tools: projection.cards(for: row))
        }
        let target: Int?
        if backward { target = matching.last { $0 < (currentIndex ?? rows.count) } ?? matching.last }
        else { target = matching.first { $0 > (currentIndex ?? -1) } ?? matching.first }
        guard let target else { return }
        followsTail = false
        position.scrollTo(id: rows[target].id, anchor: .top)
    }

    private static func isNearBottom(_ geometry: ScrollGeometry) -> Bool {
        geometry.contentSize.height - geometry.visibleRect.maxY <= 36
    }

    private func matches(_ row: TimelineRow, tools: [String: ToolCard]) -> Bool {
        guard !query.isEmpty else { return true }
        return row.copyableText.localizedStandardContains(query) || tools.values.contains {
            "\($0.name) \($0.arguments) \($0.output)".localizedStandardContains(query)
        }
    }
}

extension TimelineRow {
    var copyableText: String {
        switch content {
        case let .user(blocks), let .assistant(blocks, _, _, _), let .toolResult(_, _, blocks, _, _):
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
    let bottom: CGFloat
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

private struct ToolCard: Equatable, Identifiable {
    enum Status: String {
        case requested = "Requested"
        case active = "Running"
        case finished = "Finished"
        case failed = "Failed"
    }

    let id: String
    let name: String
    let target: String
    let arguments: String
    let output: String
    let result: [ContentBlock]?
    let status: Status
}

private struct ToolProjection {
    let tools: [String: ToolCallItem]
    var attached = Set<String>()
    var results: [String: TimelineRowContent] = [:]

    init(rows: [TimelineRow], tools: [String: ToolCallItem]) {
        self.tools = tools
        for row in rows {
            switch row.content {
            case let .assistant(blocks, _, _, _):
                for case let .toolCall(_, id, _, _, _) in blocks where !id.isEmpty {
                    attached.insert(id)
                }
            case let .toolResult(id, _, _, _, _) where !id.isEmpty:
                results[id] = row.content
            default:
                break
            }
        }
    }

    func cards(for row: TimelineRow) -> [String: ToolCard] {
        guard case let .assistant(blocks, _, _, _) = row.content else { return [:] }
        var cards: [String: ToolCard] = [:]
        for case let .toolCall(blockID, id, name, arguments, value) in blocks {
            cards[blockID] = card(key: blockID, callID: id, name: name, arguments: arguments, value: value)
        }
        return cards
    }

    func isJoinedResult(_ row: TimelineRow) -> Bool {
        guard case let .toolResult(id, _, _, _, _) = row.content else { return false }
        return attached.contains(id)
    }

    var standalone: [ToolCard] {
        tools.values.filter { !attached.contains($0.id) && results[$0.id] == nil }
            .sorted { $0.id < $1.id }
            .map { card(key: $0.id, callID: $0.id, name: $0.toolName, arguments: $0.argsSummary) }
    }

    private func card(key: String, callID: String, name: String, arguments: String, value: JSONValue? = nil) -> ToolCard {
        let live = tools[callID]
        let title = name.isEmpty ? (live?.toolName ?? "Tool") : name
        let details = arguments.isEmpty ? (live?.argsSummary ?? "") : arguments
        let target = ToolLogTarget.label(arguments: value, fallback: details)
        if case let .toolResult(_, _, content, failed, _) = results[callID] {
            return ToolCard(id: key, name: title, target: target, arguments: details,
                            output: "", result: content, status: failed ? .failed : .finished)
        }
        return ToolCard(id: key, name: title, target: target, arguments: details,
                        output: live?.output ?? "", result: nil, status: status(of: live))
    }

    private func status(of live: ToolCallItem?) -> ToolCard.Status {
        guard let live else { return .requested }
        if live.isError { return .failed }
        return live.isActive ? .active : .finished
    }
}

private struct TranscriptRowView: View, Equatable {
    let row: TimelineRow
    let tools: [String: ToolCard]
    let showThinking: Bool
    let toolExpansion: ToolExpansion

    var body: some View {
        switch row.content {
        case let .user(blocks):
            turn("You", blocks: blocks, streaming: false)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RedEyeBrand.subtleSurface, in: RoundedRectangle(cornerRadius: 10))
        case let .assistant(blocks, streaming, stopReason, error):
            turn("Assistant", blocks: blocks, streaming: streaming)
            if let error {
                TimelineBanner(title: "Assistant Error", text: error, failed: true)
                    .frame(maxWidth: 720, alignment: .leading)
            } else if stopReason == "aborted" {
                TimelineBanner(title: "Run Aborted", text: "")
                    .frame(maxWidth: 720, alignment: .leading)
            }
        case let .toolResult(id, name, content, failed, _):
            ToolDisclosureView(
                card: ToolCard(id: id, name: name, target: "", arguments: "", output: "",
                               result: content, status: failed ? .failed : .finished),
                expansion: toolExpansion
            )
                .frame(maxWidth: 720, alignment: .leading)
        case let .bashExecution(command, output, exitCode, cancelled, truncated, excluded):
            TimelineBanner(title: shellTitle(exitCode, cancelled, truncated, excluded), text: "\(command)\n\(output)", failed: (exitCode ?? 0) != 0)
                .frame(maxWidth: 720, alignment: .leading)
        case let .system(text):
            TimelineBanner(title: "System", text: text)
                .frame(maxWidth: 720, alignment: .leading)
        case let .custom(type, text, _):
            TimelineBanner(title: type, text: text)
                .frame(maxWidth: 720, alignment: .leading)
        case let .branchSummary(text, _):
            TimelineBanner(title: "Branch Summary", text: text)
                .frame(maxWidth: 720, alignment: .leading)
        case let .compactionSummary(text, _):
            TimelineBanner(title: "Compaction Summary", text: text)
                .frame(maxWidth: 720, alignment: .leading)
        case let .errorBanner(message, aborted):
            TimelineBanner(title: aborted ? "Run Aborted" : "Error", text: message, failed: !aborted)
                .frame(maxWidth: 720, alignment: .leading)
        }
    }

    private func turn(_ title: String, blocks: [ContentBlock], streaming: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.filter { block in
                if case .thinking = block { return showThinking }
                return true
            }) { block in
                if let card = tools[block.id] {
                    ToolDisclosureView(card: card, expansion: toolExpansion)
                        .equatable()
                        .frame(maxWidth: 720, alignment: .leading)
                } else {
                    TranscriptBlockView(block: block, streaming: streaming).equatable()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func shellTitle(_ code: Int?, _ cancelled: Bool, _ truncated: Bool, _ excluded: Bool) -> String {
        var parts = ["Shell Command"]
        if cancelled { parts.append("Cancelled") }
        if let code { parts.append("Exit \(code)") }
        if truncated { parts.append("Output truncated") }
        if excluded { parts.append("Excluded from context") }
        return parts.joined(separator: " • ")
    }
}

private struct TranscriptBlockView: View, Equatable {
    let block: ContentBlock
    let streaming: Bool

    var body: some View {
        switch block {
        case let .text(_, text):
            MarkdownBlockView(text: text, isStreaming: streaming).equatable()
        case let .thinking(_, thinking):
            DisclosureGroup("Thinking") { Text(verbatim: thinking).textSelection(.enabled) }
        case let .image(_, data, mimeType):
            BoundedImagePreview(data: data, mimeType: mimeType)
        case .toolCall:
            EmptyView()
        }
    }
}

private struct ToolDisclosureView: View, Equatable {
    let card: ToolCard
    let expansion: ToolExpansion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.displayScale) private var displayScale
    @State private var expanded = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.card == rhs.card && lhs.expansion == rhs.expansion
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    statusIcon
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    HStack(spacing: 0) {
                        Text(verbatim: card.name)
                            .font(.system(size: 13, weight: .medium))
                            .layoutPriority(1)
                        if !card.target.isEmpty {
                            Text(verbatim: "(\(card.target))")
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .truncationMode(.middle)
                        }
                    }
                    .lineLimit(1)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue("\(card.status.rawValue), \(expanded ? "Expanded" : "Collapsed")")
            .help(card.status.rawValue)

            if expanded {
                output
            } else if card.status == .failed {
                let error = card.result.map(blockText) ?? card.output
                if !error.isEmpty {
                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(RedEyeBrand.accent)
                        .lineLimit(3)
                        .modifier(ToolOutputGuide(lineWidth: 1 / displayScale))
                }
            }
        }
        .onChange(of: expansion, initial: true) { expanded = expansion.expanded }
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !card.arguments.isEmpty { Text(verbatim: card.arguments).font(.callout.monospaced()) }
            if let result = card.result {
                ForEach(result) { block in TranscriptBlockView(block: block, streaming: false).equatable() }
            } else if !card.output.isEmpty {
                Text(verbatim: card.output).font(.callout.monospaced())
            }
        }
        .modifier(ToolOutputGuide(lineWidth: 1 / displayScale))
    }

    @ViewBuilder private var statusIcon: some View {
        switch card.status {
        case .requested:
            if differentiateWithoutColor {
                Circle().strokeBorder(.secondary.opacity(0.55), lineWidth: 1)
            } else {
                Circle().fill(.secondary.opacity(0.45))
            }
        case .active:
            if reduceMotion {
                Circle().strokeBorder(RedEyeBrand.working, lineWidth: 1.25)
            } else {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
                    .fixedSize()
                    .scaleEffect(0.55)
                    .tint(RedEyeBrand.working)
            }
        case .finished:
            if differentiateWithoutColor {
                Image(systemName: "checkmark")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(RedEyeBrand.working)
            } else {
                Circle().fill(RedEyeBrand.working)
            }
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 7))
                .foregroundStyle(RedEyeBrand.accent)
        }
    }
}

private struct ToolOutputGuide: ViewModifier {
    let lineWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(.leading, 12)
            .padding(.bottom, 4)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(RedEyeBrand.hairline)
                    .frame(width: lineWidth)
            }
            .overlay(alignment: .bottomLeading) {
                Rectangle()
                    .fill(RedEyeBrand.hairline)
                    .frame(width: 7, height: lineWidth)
            }
            .padding(.leading, 3)
            .textSelection(.enabled)
    }
}

private struct TimelineBanner: View {
    let title: String
    let text: String
    var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.callout.weight(.medium))
                .foregroundStyle(failed ? RedEyeBrand.accent : .secondary)
            if !text.isEmpty {
                Text(verbatim: text)
                    .font(.system(size: 14))
                    .lineSpacing(4)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

private struct EmptyConversationView: View {
    let directory: URL?
    let chooseWorkspace: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            if let directory {
                Label(directory.lastPathComponent, systemImage: "folder")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .help(directory.path)
            } else if let chooseWorkspace {
                Button("Choose Workspace…", systemImage: "folder.badge.plus", action: { chooseWorkspace() })
                    .buttonStyle(ComposerControlStyle())
            }
            HStack(spacing: 8) {
                hintBadge("/", label: "Commands")
                hintBadge("@", label: "Files")
                hintBadge("!", label: "Shell")
            }
        }
        .font(.system(size: 14, weight: .medium))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func hintBadge(_ key: String, label: String) -> some View {
        Text(key)
            .font(.caption.monospaced().weight(.medium))
            .foregroundStyle(.secondary)
            .frame(width: 22, height: 20)
            .background(RedEyeBrand.subtleSurface, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityLabel("\(key), \(label)")
            .help(label)
    }
}

extension SessionTranscript {
    func matchCount(for query: String) -> Int {
        guard !query.isEmpty else { return 0 }
        let projection = ToolProjection(rows: rows, tools: tools)
        return rows.reduce(0) { count, row in
            guard !projection.isJoinedResult(row) else { return count }
            let cards = projection.cards(for: row)
            let rowMatches = row.copyableText.localizedStandardContains(query) || cards.values.contains {
                "\($0.name) \($0.arguments) \($0.output)".localizedStandardContains(query)
            }
            return count + (rowMatches ? 1 : 0)
        }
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
