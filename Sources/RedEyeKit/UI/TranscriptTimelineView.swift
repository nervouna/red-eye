import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct TranscriptTimelineView: View {
    let session: SessionCoordinator
    let query: String
    let restoredOffset: CGFloat?
    let showThinking: Bool
    let toolExpansion: ToolExpansion
    let navigation: TranscriptNavigation?
    @Binding var selection: TimelineRowIdentity?
    let inspect: () -> Void
    let saveOffset: (CGFloat?) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var didRestoreOffset = false
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var followsTail = true
    @State private var userScrolling = false

    var body: some View {
        let state = session.transcript
        let rows = state.rows
        if rows.isEmpty && state.tools.isEmpty && !state.historyTruncated && state.directShellCommandId == nil {
            EmptyConversationView(directory: session.librarySummary.directory ?? session.controls.workingDirectory)
        } else {
            timeline(state, rows: rows)
        }
    }

    private func timeline(_ state: SessionTranscript, rows: [TimelineRow]) -> some View {
        let projection = ToolProjection(rows: rows, tools: state.tools)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if state.historyTruncated {
                    TimelineBanner(title: "Older History Unavailable", text: "This history exceeds the RPC record limit. Open the session in Pi to see the complete history.")
                }
                ForEach(rows) { row in
                    let tools = projection.cards(for: row)
                    if !projection.isJoinedResult(row), matches(row, tools: tools) {
                        TranscriptRowView(row: row, tools: tools, showThinking: showThinking, toolExpansion: toolExpansion)
                            .equatable()
                            .id(row.id)
                            .background(selection == row.id ? Color.accentColor.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 10))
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
            }
            .scrollTargetLayout()
            .frame(maxWidth: 800)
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
            guard !didRestoreOffset, !rows.isEmpty, let restoredOffset else { return }
            didRestoreOffset = true
            followsTail = false
            position.scrollTo(y: restoredOffset)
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
                            Capsule().strokeBorder(.quaternary, lineWidth: 1)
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

private struct ToolCard: Equatable, Identifiable {
    let id: String
    let name: String
    let arguments: String
    let output: String
    let result: [ContentBlock]?
    let active: Bool
    let failed: Bool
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
        for case let .toolCall(blockID, id, name, arguments, _) in blocks {
            cards[blockID] = card(key: blockID, callID: id, name: name, arguments: arguments)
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

    private func card(key: String, callID: String, name: String, arguments: String) -> ToolCard {
        let live = tools[callID]
        if case let .toolResult(_, _, content, failed, _) = results[callID] {
            return ToolCard(id: key, name: name, arguments: arguments, output: "", result: content, active: false, failed: failed)
        }
        return ToolCard(
            id: key, name: name.isEmpty ? (live?.toolName ?? "Tool") : name,
            arguments: arguments.isEmpty ? (live?.argsSummary ?? "") : arguments,
            output: live?.output ?? "", result: nil, active: live?.isActive == true, failed: live?.isError == true
        )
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
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: 720, alignment: .leading)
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
            ToolDisclosureView(card: ToolCard(id: id, name: name, arguments: "", output: "", result: content, active: false, failed: failed),
                               expansion: toolExpansion)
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
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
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
    @State private var expanded = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.card == rhs.card && lhs.expansion == rhs.expansion
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if !card.arguments.isEmpty { Text(verbatim: card.arguments).font(.callout.monospaced()) }
            if let result = card.result {
                ForEach(result) { block in TranscriptBlockView(block: block, streaming: false).equatable() }
            } else if !card.output.isEmpty {
                Text(verbatim: card.output).font(.callout.monospaced())
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    statusIcon
                    Text(verbatim: card.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if !card.arguments.isEmpty {
                        Text(verbatim: card.arguments)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(card.failed ? Color.red : Color.secondary)
                }
                if card.failed {
                    let error = card.result.map(blockText) ?? card.output
                    if !error.isEmpty {
                        Text(verbatim: error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .lineLimit(3)
                    }
                }
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .textSelection(.enabled)
        .onChange(of: expansion, initial: true) { expanded = expansion.expanded }
    }

    @ViewBuilder
    private var statusIcon: some View {
        if card.active {
            ProgressView()
                .controlSize(.mini)
        } else if card.failed {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.red)
        } else if card.result != nil || !card.output.isEmpty {
            Image(systemName: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.green)
        } else {
            Image(systemName: "clock")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var status: String {
        if card.active { return "Running" }
        if card.failed { return "Failed" }
        if card.result != nil || !card.output.isEmpty { return "Finished" }
        return "Requested"
    }
}

private struct TimelineBanner: View {
    let title: String
    let text: String
    var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.headline).foregroundStyle(failed ? Color.red : Color.primary)
            if !text.isEmpty {
                Text(verbatim: text).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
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

    var body: some View {
        VStack(spacing: 14) {
            if let directory {
                VStack(spacing: 4) {
                    Label(directory.lastPathComponent, systemImage: "folder")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(NSString(string: directory.path).abbreviatingWithTildeInPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                VStack(spacing: 4) {
                    Label("New Conversation", systemImage: "bubble.left.and.text.bubble.right")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("Choose a workspace above or start typing below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 14) {
                hintBadge("/", label: "Commands")
                hintBadge("@", label: "Files")
                hintBadge("!", label: "Shell")
            }
            .foregroundStyle(.tertiary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    private func hintBadge(_ key: String, label: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.caption.monospaced().weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
            Text(label)
                .font(.caption)
        }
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
