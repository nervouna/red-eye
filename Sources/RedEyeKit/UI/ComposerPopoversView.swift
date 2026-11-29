import Observation
import SwiftUI

enum CompletionNavigation {
    static func move(current: Int?, count: Int, delta: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else {
            return delta >= 0 ? 0 : count - 1
        }
        let next = (current + delta) % count
        return next >= 0 ? next : next + count
    }

    static func clamp(_ current: Int?, count: Int) -> Int? {
        guard count > 0, let current else { return nil }
        return min(max(current, 0), count - 1)
    }
}

enum CompletionKeyAction {
    case moveUp
    case moveDown
    case accept
}

@MainActor
@Observable
final class CompletionController {
    var isPresented = false
    var highlightedIndex: Int?
    var itemCount = 0
    var acceptRequestID = 0

    func updateItems(count: Int) {
        itemCount = count
        if count == 0 {
            highlightedIndex = nil
        } else if let current = highlightedIndex {
            highlightedIndex = CompletionNavigation.clamp(current, count: count)
        } else {
            highlightedIndex = 0
        }
    }

    func reset() {
        isPresented = false
        itemCount = 0
        highlightedIndex = nil
    }

    func handle(_ action: CompletionKeyAction) -> Bool {
        guard isPresented, itemCount > 0 else { return false }
        switch action {
        case .moveUp:
            highlightedIndex = CompletionNavigation.move(current: highlightedIndex, count: itemCount, delta: -1)
            return true
        case .moveDown:
            highlightedIndex = CompletionNavigation.move(current: highlightedIndex, count: itemCount, delta: 1)
            return true
        case .accept:
            guard highlightedIndex != nil else { return false }
            acceptRequestID += 1
            return true
        }
    }
}

struct ComposerPopoversView: ViewModifier {
    @Bindable var window: WindowState
    let session: SessionCoordinator
    let cursorOffset: Int?
    @Binding var ignoredCompletion: Completion?
    @Binding var palette: SlashCommandPalette?
    let controller: CompletionController
    let replaceDraft: (String, Int) -> Void

    enum Completion: Equatable {
        case path(text: String, cursor: Int, directory: URL, query: String)
        case slash(query: String)

        static func active(in text: String, cursorOffset: Int?, directory: URL?) -> Self? {
            if text.hasPrefix("/"), !text.dropFirst().contains(where: \.isWhitespace) {
                return .slash(query: text)
            }
            let offset = min(max(cursorOffset ?? text.utf16.count, 0), text.utf16.count)
            guard let directory, let index = Range(NSRange(location: offset, length: 0), in: text)?.lowerBound,
                  let token = AtPathSearcher.extractToken(in: text, cursorIndex: index) else { return nil }
            return .path(text: text, cursor: offset, directory: directory, query: token.query)
        }

        func hasSameKind(as other: Self?) -> Bool {
            switch (self, other) {
            case (.slash, .slash), (.path, .path): true
            default: false
            }
        }
    }

    private var completion: Completion? {
        Completion.active(in: session.draftText, cursorOffset: cursorOffset, directory: session.librarySummary.directory)
    }

    private var isPopoverPresented: Bool {
        completion != nil && completion != ignoredCompletion
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: completion) { old, new in
                if ignoredCompletion != new { ignoredCompletion = nil }
                if let new {
                    if !new.hasSameKind(as: old) {
                        controller.highlightedIndex = nil
                    }
                } else {
                    controller.reset()
                }
            }
            .onChange(of: isPopoverPresented, initial: true) { _, presented in
                if presented {
                    controller.isPresented = true
                } else {
                    controller.reset()
                }
            }
            .popover(isPresented: Binding(get: { isPopoverPresented }, set: { presented in
                if !presented {
                    ignoredCompletion = completion
                    controller.reset()
                }
            }), arrowEdge: .bottom) {
                completionPanel
            }
    }

    @ViewBuilder private var completionPanel: some View {
        switch completion {
        case let .slash(query):
            SlashPalettePanel(session: session, query: query, palette: $palette, controller: controller) { entry in
                ignoredCompletion = completion
                controller.reset()
                window.selectSlashEntry(entry)
            }
        case let .path(text, cursor, directory, query):
            AtPathPanel(directory: directory, query: query, controller: controller) { match, attach in
                selectPath(match, attach: attach, text: text, cursor: cursor)
            }
        case nil:
            EmptyView()
        }
    }

    private func selectPath(_ match: AtPathMatch, attach: Bool, text: String, cursor: Int) {
        guard let index = Range(NSRange(location: cursor, length: 0), in: text)?.lowerBound,
              let token = AtPathSearcher.extractToken(in: text, cursorIndex: index) else { return }
        ignoredCompletion = completion
        controller.reset()
        if attach {
            Task {
                let accepted = await window.attachComposerFiles([match.url], to: session)
                guard accepted, session === window.session, session.draftText == text else { return }
                let update = AtPathSearcher.consumeTokenForAttachment(in: text, token: token)
                replaceDraft(update.text, update.nextCursorIndex.utf16Offset(in: update.text))
            }
        } else {
            let update = AtPathSearcher.applyPathReferenceReplacement(in: text, token: token, relativePath: match.relativePath)
            replaceDraft(update.text, update.nextCursorIndex.utf16Offset(in: update.text))
        }
    }
}

private struct AtPathPanel: View {
    let directory: URL
    let query: String
    let controller: CompletionController
    let select: (AtPathMatch, Bool) -> Void
    @State private var matches: [AtPathMatch] = []
    @State private var status: String? = "Searching workspace…"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Paths in \(directory.lastPathComponent)").font(.headline)
            if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                            let selected = controller.highlightedIndex == index
                            HStack(spacing: 6) {
                                Button { select(match, false) } label: {
                                    Text(match.relativePath)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Insert \(match.relativePath)")
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                Button("Attach \(match.relativePath)", systemImage: "paperclip") { select(match, true) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .modifier(ComposerOptionHighlight(selected: selected))
                            .id(match.id)
                        }
                    }
                }
                .frame(maxHeight: 215)
                .onChange(of: controller.highlightedIndex) { _, index in
                    guard let index, matches.indices.contains(index) else { return }
                    proxy.scrollTo(matches[index].id, anchor: .center)
                }
            }
        }
        .padding(12)
        .frame(width: 350)
        .onChange(of: matches.map(\.id), initial: true) {
            controller.updateItems(count: matches.count)
        }
        .onChange(of: query) {
            controller.updateItems(count: matches.count)
        }
        .onChange(of: controller.acceptRequestID) {
            guard let index = CompletionNavigation.clamp(controller.highlightedIndex, count: matches.count) else { return }
            select(matches[index], false)
        }
        .task(id: Search(directory: directory, query: query)) {
            status = "Searching workspace…"
            matches = []
            do {
                try await Task.sleep(for: .milliseconds(120))
                let found = try await AtPathSearcher().search(query: query, in: directory)
                guard !Task.isCancelled else { return }
                matches = found
                status = found.isEmpty ? "No matching paths" : nil
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }

    private struct Search: Equatable {
        let directory: URL
        let query: String
    }
}

private struct SlashPalettePanel: View {
    let session: SessionCoordinator
    let query: String
    @Binding var palette: SlashCommandPalette?
    let controller: CompletionController
    let select: (SlashCommandEntry) -> Void
    @State private var status: String?
    private static let builtInPalette = SlashCommandPalette()

    var body: some View {
        let entries = (palette ?? Self.builtInPalette).filter(query: query)
        VStack(alignment: .leading, spacing: 8) {
            Text("Commands").font(.headline)
            if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            if entries.isEmpty { Text("No matching commands").foregroundStyle(.secondary) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            let selected = controller.highlightedIndex == index
                            Button { select(entry) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(entry.slashName).font(.body.monospaced())
                                        Spacer()
                                        Text(entry.originBadgeText)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    if let description = entry.description {
                                        Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .modifier(ComposerOptionHighlight(selected: selected))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .id(entry.id)
                        }
                    }
                }
                .frame(maxHeight: 240)
                .onChange(of: controller.highlightedIndex) { _, index in
                    guard let index, entries.indices.contains(index) else { return }
                    proxy.scrollTo(entries[index].id, anchor: .center)
                }
            }
        }
        .padding(12)
        .frame(width: 365)
        .onChange(of: entries.map(\.id), initial: true) {
            controller.updateItems(count: entries.count)
        }
        .onChange(of: query) {
            controller.updateItems(count: entries.count)
        }
        .onChange(of: controller.acceptRequestID) {
            guard let index = CompletionNavigation.clamp(controller.highlightedIndex, count: entries.count) else { return }
            select(entries[index])
        }
        .task(id: session.controls.workerPhase) {
            guard session.controls.workerPhase == .ready else {
                status = "Pi commands are available after Send or Resume."
                return
            }
            status = "Loading Pi commands…"
            do {
                let commands = try await session.loadSlashCommands()
                guard !Task.isCancelled else { return }
                palette = SlashCommandPalette(discoveredCommands: commands)
                status = nil
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }
}

struct ComposerPickerPanel: View {
    let picker: ComposerPicker
    let session: SessionCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var models: [ModelOption] = []
    @State private var levels: [ThinkingLevel] = []
    @State private var status: String? = "Loading…"
    @State private var busy = false
    @FocusState private var focusedOption: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    switch picker {
                    case .model:
                        ForEach(models) { model in
                            option(model.label, id: model.id, selected: session.selectedModelLabel == model.id) {
                                _ = try await session.setModel(provider: model.provider, modelId: model.modelID)
                            }
                        }
                    case .thinking:
                        ForEach(levels, id: \.self) { level in
                            option(level.rawValue, id: level.rawValue, selected: session.controls.thinkingLevel == level) {
                                try await session.setThinkingLevel(level)
                            }
                        }
                    }
                }
                .disabled(busy)
            }
            .frame(maxHeight: 260)
        }
        .padding(12)
        .frame(width: 320)
        .task(id: session.controls.workerPhase) { await load() }
    }

    private var title: String {
        switch picker {
        case .model: "Model"
        case .thinking: "Thinking Level"
        }
    }

    private func load() async {
        guard session.controls.workerPhase == .ready else {
            status = "Pi default. Send or resume to load choices."
            return
        }
        do {
            switch picker {
            case .model: models = try await session.loadAvailableModels().compactMap(ModelOption.init)
            case .thinking: levels = try await session.loadAvailableThinkingLevels()
            }
            status = models.isEmpty && levels.isEmpty ? "No choices available" : nil
        } catch {
            if !Task.isCancelled { status = error.localizedDescription }
        }
    }

    private func option(_ title: String, id: String, selected: Bool, action: @escaping () async throws -> Void) -> some View {
        Button {
            busy = true
            Task {
                defer { busy = false }
                do {
                    try await action()
                    dismiss()
                } catch { status = error.localizedDescription }
            }
        } label: {
            HStack {
                Text(title).lineLimit(2)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(RedEyeBrand.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .modifier(ComposerOptionHighlight(selected: selected || focusedOption == id))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedOption, equals: id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ModelOption: Identifiable {
    let provider: String
    let modelID: String
    let label: String
    var id: String { "\(provider)/\(modelID)" }

    init?(_ model: JSONValue) {
        guard let provider = model["provider"]?.stringValue, let modelID = model["id"]?.stringValue else { return nil }
        self.provider = provider
        self.modelID = modelID
        label = model["name"]?.stringValue.map { "\($0) (\(provider))" } ?? "\(provider)/\(modelID)"
    }
}

struct ContextRing: View {
    let snapshot: ContextUsageSnapshot
    let activate: () -> Void

    var body: some View {
        Button(action: { activate() }) {
            HStack(spacing: 5) {
                ZStack {
                    Circle().strokeBorder(.secondary.opacity(0.3), lineWidth: 1.5)
                    if let percent = snapshot.percent {
                        Circle().trim(from: 0, to: percent / 100)
                            .stroke(RedEyeBrand.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .padding(0.75)
                    }
                }
                .frame(width: 16, height: 16)
                Text(snapshot.percent == nil ? "—" : snapshot.ringDisplayText)
                    .font(.caption.monospacedDigit())
            }
        }
        .buttonStyle(ComposerControlStyle())
        .fixedSize()
        .help(snapshot.accessibleLabel)
        .accessibilityLabel(snapshot.accessibleLabel)
        .accessibilityHint("Show Context in Session Info")
    }
}

struct ComposerControlStyle: ButtonStyle {
    var foreground: Color = .secondary
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius)
        let highlighted = isEnabled && (hovering || configuration.isPressed)
        return configuration.label
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .frame(height: RedEyeMetrics.controlHeight)
            .background(highlighted ? RedEyeBrand.subtleSurface : .clear, in: shape)
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 }
    }
}

private struct ComposerOptionHighlight: ViewModifier {
    let selected: Bool

    func body(content: Content) -> some View {
        content.background(
            selected ? RedEyeBrand.accent.opacity(0.12) : .clear,
            in: RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius)
        )
    }
}
