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
    let window: WindowState
    let session: SessionCoordinator
    let starterRequest: ComposerStarterRequest?
    @Binding var cursorOffset: Int?
    @Binding var ignoredCompletion: Completion?
    @Binding var palette: SlashCommandPalette?
    @Binding var controller: CompletionController?
    let replaceDraft: (String, Int) -> Void

    enum Completion: Equatable {
        case path(text: String, cursor: Int, directory: URL, query: String)
        case slash(query: String)
        case shell(text: String, cursor: Int)

        static func active(in text: String, cursorOffset: Int?, directory: URL?) -> Self? {
            let offset = min(max(cursorOffset ?? text.utf16.count, 0), text.utf16.count)
            guard let index = Range(NSRange(location: offset, length: 0), in: text)?.lowerBound.samePosition(in: text) else {
                return nil
            }
            if index == text.endIndex || text[index].isWhitespace {
                let prefix = text[..<index]
                if prefix.hasPrefix("/"), !prefix.contains(where: \.isWhitespace) {
                    return .slash(query: String(prefix))
                }
                if prefix == "!" || prefix == "!!" {
                    return .shell(text: text, cursor: offset)
                }
            }
            guard let directory, let token = AtPathSearcher.extractToken(in: text, cursorIndex: index) else { return nil }
            return .path(text: text, cursor: offset, directory: directory, query: token.query)
        }

        func hasSameKind(as other: Self?) -> Bool {
            switch (self, other) {
            case (.slash, .slash), (.path, .path), (.shell, .shell): true
            default: false
            }
        }
    }

    private var completion: Completion? {
        Completion.active(in: session.draftText, cursorOffset: cursorOffset, directory: session.librarySummary.directory)
    }

    private func presented(_ current: Completion?) -> Completion? {
        current != ignoredCompletion ? current : nil
    }

    func body(content: Content) -> some View {
        updating(content)
            .background {
                if let panel = presentedPanel {
                    Color.clear
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .popover(isPresented: panel.$isPresented, arrowEdge: .bottom) { panel }
                        .id(ObjectIdentifier(panel.controller))
                }
            }
    }

    func updating<Anchor: View>(_ anchor: Anchor) -> some View {
        let current = completion
        let pending = controller == nil ? presented(current) : nil
        return anchor
            .onChange(of: current) { old, new in
                if ignoredCompletion != new { ignoredCompletion = nil }
                if let new {
                    if !new.hasSameKind(as: old) { controller?.highlightedIndex = nil }
                } else {
                    resetController()
                }
            }
            .onChange(of: pending, initial: true) { _, request in
                guard let request, controller == nil, presented(completion) == request else { return }
                let owner = CompletionController()
                owner.isPresented = true
                controller = owner
            }
            .onChange(of: starterRequest, initial: true) {
                guard let starterRequest else { return }
                ignoredCompletion = nil
                let draft = session.draftText
                let edit = starterRequest.starter.inserting(into: draft, cursorOffset: cursorOffset)
                if edit.text == draft, edit.cursor == (cursorOffset ?? draft.utf16.count) {
                    window.focusComposer()
                } else {
                    replaceDraft(edit.text, edit.cursor)
                }
            }
    }

    var presentedPanel: ComposerCompletionPanel? {
        guard let controller, let current = presented(completion) else { return nil }
        return ComposerCompletionPanel(
            window: window, session: session, completion: current, palette: $palette, controller: controller,
            isPresented: presentation(for: controller),
            isCurrent: {
                session === window.session && self.controller === controller && presented(completion) == current
            },
            canConsumeAttachment: {
                session === window.session && ignoredCompletion == current && completion == current
            },
            replaceDraft: replaceDraft
        )
    }

    func handle(_ action: CompletionKeyAction) -> Bool {
        guard let controller, session === window.session, presented(completion) != nil else { return false }
        return controller.handle(action)
    }

    func dismissCompletion() -> Bool {
        guard let current = presented(completion), session === window.session else { return false }
        ignoredCompletion = current
        resetController()
        return true
    }

    private func resetController() {
        guard let owner = controller else { return }
        owner.reset()
        controller = nil
    }

    private func presentation(for owner: CompletionController) -> Binding<Bool> {
        Binding {
            controller === owner && presented(completion) != nil
        } set: { isPresented in
            guard !isPresented, controller === owner else { return }
            _ = dismissCompletion()
        }
    }
}

struct ComposerCompletionPanel: View {
    let window: WindowState
    let session: SessionCoordinator
    let completion: ComposerPopoversView.Completion
    @Binding var palette: SlashCommandPalette?
    let controller: CompletionController
    @Binding var isPresented: Bool
    let isCurrent: () -> Bool
    let canConsumeAttachment: () -> Bool
    let replaceDraft: (String, Int) -> Void

    var body: some View {
        switch completion {
        case let .slash(query):
            SlashPalettePanel(session: session, query: query, palette: $palette, controller: controller) { entry in
                guard isCurrent() else { return }
                isPresented = false
                let tail = session.draftText.dropFirst(query.count)
                let suffix = tail.isEmpty ? nil : String(tail.dropFirst())
                window.selectSlashEntry(entry, preservingSuffix: suffix)
            }
        case let .shell(text, cursor):
            ShellStarterPanel(controller: controller) { prefix in
                guard isCurrent() else { return }
                isPresented = false
                let tail = text.dropFirst(cursor)
                let rest = tail.isEmpty ? " " : String(tail)
                replaceDraft(prefix + rest, prefix.utf16.count + 1)
            }
        case let .path(text, cursor, directory, query):
            AtPathPanel(directory: directory, query: query, controller: controller) { match, attach in
                selectPath(match, attach: attach, text: text, cursor: cursor)
            }
        }
    }

    private func selectPath(_ match: AtPathMatch, attach: Bool, text: String, cursor: Int) {
        guard isCurrent(),
              let index = Range(NSRange(location: cursor, length: 0), in: text)?.lowerBound,
              let token = AtPathSearcher.extractToken(in: text, cursorIndex: index) else { return }
        isPresented = false
        if attach {
            Task {
                let accepted = await window.attachComposerFiles([match.url], to: session)
                guard accepted, canConsumeAttachment() else { return }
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

private struct ShellStarterPanel: View {
    let controller: CompletionController
    let select: (String) -> Void
    private let prefixes = ["!", "!!"]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Run Shell").font(.headline)
            ForEach(prefixes.indices, id: \.self) { index in
                let selected = controller.highlightedIndex == index
                Button {
                    select(prefixes[index])
                } label: {
                    HStack {
                        Text(prefixes[index]).font(.callout.monospaced())
                        Text(index == 0 ? "Include output in the conversation" : "Keep output out of model context")
                        Spacer(minLength: 0)
                    }
                    .padding(6)
                    .modifier(ComposerOptionHighlight(selected: selected))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(12)
        .frame(width: 320)
        .onAppear { controller.updateItems(count: prefixes.count) }
        .onChange(of: controller.acceptRequestID) {
            guard let index = controller.highlightedIndex, prefixes.indices.contains(index) else { return }
            select(prefixes[index])
        }
    }
}

struct ComposerPickerPanel: View {
    let picker: ComposerPicker
    let session: SessionCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var liveModels: [ModelOption] = []
    @State private var liveLevels: [ThinkingLevel] = []
    @State private var status: String?
    @State private var busy = false

    private var isLive: Bool { session.controls.workerPhase == .ready }
    private var models: [ModelOption] {
        let source = isLive ? liveModels : session.offlineOptions.models
        var seen: Set<String> = []
        return source.filter { seen.insert($0.id).inserted }.sorted {
            if $0.provider != $1.provider { return $0.provider < $1.provider }
            let order = $0.label.localizedStandardCompare($1.label)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private var levels: [ThinkingLevel] { isLive ? liveLevels : ThinkingLevel.allCases }

    var body: some View {
        let choices = options
        VStack(alignment: .leading, spacing: 8) {
            Text(picker == .model ? "Model" : "Thinking Level").font(.headline)
            if let status, !choices.isEmpty {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            PickerOptionList(
                options: choices,
                selectedID: picker == .model ? session.presentedModelID : session.presentedThinkingLevel.rawValue,
                searchPrompt: picker == .model ? "Search models" : "Search levels",
                emptyMessage: status ?? (isLive ? "No choices available" : "No models configured for offline selection"),
                focusRequest: 0
            ) { id in
                select(id)
            } cancel: {
                dismiss()
            }
            .disabled(busy)
        }
        .padding(12)
        .frame(width: 330)
        .task(id: session.controls.workerPhase) { await load() }
    }

    private var options: [PickerOption] {
        switch picker {
        case .model:
            return models.map { model in
                let title = model.name ?? model.modelID
                let subtitle = model.name == nil ? nil : model.modelID
                return PickerOption(id: model.id, title: title, group: model.provider, subtitle: subtitle)
            }
        case .thinking:
            return levels.map { PickerOption(id: $0.rawValue, title: $0.rawValue.capitalized) }
        }
    }

    private func load() async {
        status = nil
        guard isLive else {
            liveModels = []
            liveLevels = []
            await session.refreshOfflineOptions()
            return
        }
        status = "Loading choices…"
        do {
            switch picker {
            case .model:
                let result = try await session.loadAvailableModels()
                guard !Task.isCancelled else { return }
                liveModels = result.compactMap { ModelOption($0) }
            case .thinking:
                let result = try await session.loadAvailableThinkingLevels()
                guard !Task.isCancelled else { return }
                liveLevels = result
            }
            status = nil
        } catch {
            if !Task.isCancelled { status = error.localizedDescription }
        }
    }

    private func select(_ id: String) {
        guard !busy else { return }
        let model = picker == .model ? models.first(where: { $0.id == id }) : nil
        let level = picker == .thinking ? ThinkingLevel(rawValue: id) : nil
        guard model != nil || level != nil else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if let model { try await session.chooseModel(model) }
                if let level { try await session.chooseThinkingLevel(level) }
                dismiss()
            } catch {
                status = error.localizedDescription
            }
        }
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
