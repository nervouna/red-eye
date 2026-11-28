import SwiftUI

struct ComposerPopoversView: ViewModifier {
    @Bindable var window: WindowState
    let session: SessionCoordinator
    let cursorOffset: Int?
    @Binding var ignoredCompletion: Completion?
    @Binding var palette: SlashCommandPalette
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
    }

    private var completion: Completion? {
        Completion.active(in: session.draftText, cursorOffset: cursorOffset, directory: session.librarySummary.directory)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: completion) { _, new in
                if ignoredCompletion != new { ignoredCompletion = nil }
            }
            .popover(isPresented: Binding(get: { completion != nil && completion != ignoredCompletion }, set: { presented in
                if !presented { ignoredCompletion = completion }
            }), arrowEdge: .bottom) {
                completionPanel
            }
    }

    @ViewBuilder private var completionPanel: some View {
        switch completion {
        case let .slash(query):
            SlashPalettePanel(session: session, query: query, palette: $palette) { entry in
                ignoredCompletion = completion
                window.selectSlashEntry(entry)
            }
        case let .path(text, cursor, directory, query):
            AtPathPanel(directory: directory, query: query) { match, attach in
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
    let select: (AtPathMatch, Bool) -> Void
    @State private var matches: [AtPathMatch] = []
    @State private var status: String? = "Searching workspace…"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Paths in \(directory.lastPathComponent)").font(.headline)
            if let status { Text(status).foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(matches) { match in
                        HStack {
                            Button { select(match, false) } label: {
                                Text(match.relativePath).lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .help("Insert \(match.relativePath)")
                            Button("Attach \(match.relativePath)", systemImage: "paperclip") { select(match, true) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .frame(maxHeight: 215)
        }
        .padding(12)
        .frame(width: 350)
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
    @Binding var palette: SlashCommandPalette
    let select: (SlashCommandEntry) -> Void
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Commands").font(.headline)
            if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            let entries = palette.filter(query: query)
            if entries.isEmpty { Text("No matching commands").foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(entries) { entry in
                        Button { select(entry) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(entry.slashName).font(.body.monospaced())
                                    Spacer()
                                    Text(entry.nativeAction?.terminalFallback == true ? "Terminal only" : entry.originBadgeText)
                                        .font(.caption)
                                        .padding(.horizontal, 5).background(.quaternary, in: Capsule())
                                }
                                if let description = entry.description {
                                    Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(12)
        .frame(width: 365)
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

extension NativeSlashAction {
    var terminalFallback: Bool {
        switch self {
        case .tree, .scopedModels, .settings, .changelog: true
        default: false
        }
    }
}

struct ComposerPickerPanel: View {
    let picker: ComposerPicker
    let session: SessionCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var models: [ModelOption] = []
    @State private var levels: [ThinkingLevel] = []
    @State private var messages: [ForkMessage] = []
    @State private var status: String? = "Loading…"
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    switch picker {
                    case .model:
                        ForEach(models) { model in
                            option(model.label, selected: session.selectedModelLabel == model.id) {
                                _ = try await session.setModel(provider: model.provider, modelId: model.modelID)
                            }
                        }
                    case .thinking:
                        ForEach(levels, id: \.self) { level in
                            option(level.rawValue, selected: session.controls.thinkingLevel == level) {
                                try await session.setThinkingLevel(level)
                            }
                        }
                    case .fork:
                        ForEach(messages, id: \.entryId) { message in
                            option(message.text, selected: false) { try await session.fork(entryId: message.entryId) }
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
        case .fork: "Fork from User Message"
        }
    }

    private func load() async {
        guard session.controls.workerPhase == .ready else {
            status = picker == .fork ? "Resume a conversation before forking." : "Pi default. Send or resume to load choices."
            return
        }
        do {
            switch picker {
            case .model: models = try await session.loadAvailableModels().compactMap(ModelOption.init)
            case .thinking: levels = try await session.loadAvailableThinkingLevels()
            case .fork: messages = try await session.loadForkMessages()
            }
            status = models.isEmpty && levels.isEmpty && messages.isEmpty ? "No choices available" : nil
        } catch {
            if !Task.isCancelled { status = error.localizedDescription }
        }
    }

    private func option(_ title: String, selected: Bool, action: @escaping () async throws -> Void) -> some View {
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
                if selected { Image(systemName: "checkmark") }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private struct ModelOption: Identifiable {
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
}

struct ContextRing: View {
    let snapshot: ContextUsageSnapshot
    let activate: () -> Void

    var body: some View {
        Button(action: activate) {
            ZStack {
                Circle().strokeBorder(.secondary.opacity(0.35), lineWidth: 2)
                if let percent = snapshot.percent {
                    Circle().trim(from: 0, to: percent / 100)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(1)
                }
                Text(snapshot.ringDisplayText).font(.system(size: 8, weight: .semibold, design: .monospaced))
            }
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .help(snapshot.accessibleLabel)
        .accessibilityLabel(snapshot.accessibleLabel)
        .accessibilityHint("Show Context in Session Info")
    }
}
