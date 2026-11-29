import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum SessionTreeFilter: String, CaseIterable, Identifiable {
    case `default` = "Default"
    case noTools = "No Tools"
    case userOnly = "User Only"
    case labeledOnly = "Labeled Only"
    case all = "All"

    var id: Self { self }
}

struct SessionTreeProjection {
    struct Row: Identifiable {
        let id: String
        let depth: Int
        let hasChildren: Bool
        let type: String
        let role: String?
        let label: String?
        let labelTimestamp: String?
        let text: String
        let isLeaf: Bool
        let isOnActiveBranch: Bool
        let isSilentAssistant: Bool

        var branchStatusLabel: String? {
            if isLeaf { return "Current" }
            if !isOnActiveBranch { return "Other branch" }
            return nil
        }
    }

    private let entries: [Row]

    init(_ result: SessionTreeResult) {
        var stack = result.tree.reversed().map { (node: $0, depth: 0, parent: Optional<String>.none) }
        var nodes: [(node: SessionTreeResult.Node, id: String, depth: Int)] = []
        var parents: [String: String] = [:]
        var visited: Set<String> = []
        while let next = stack.popLast() {
            guard let id = next.node.entry["id"]?.stringValue, visited.insert(id).inserted else { continue }
            nodes.append((next.node, id, next.depth))
            parents[id] = next.parent
            for child in next.node.children.reversed() {
                stack.append((child, next.depth + 1, id))
            }
        }
        var active: Set<String> = []
        var cursor = result.leafId
        while let id = cursor, active.insert(id).inserted { cursor = parents[id] }
        entries = nodes.map { item in
            let entry = item.node.entry
            let message = entry["message"]
            let role = message?["role"]?.stringValue
            let text = TimelineMessageParser.extractPlainText(from: message?["content"])
            let stop = message?["stopReason"]?.stringValue
            let silent = role == "assistant" && text.isEmpty && (stop == nil || stop == "stop" || stop == "toolUse")
            let type = entry["type"]?.stringValue ?? "Entry"
            let summary = entry["summary"]?.stringValue ?? entry["name"]?.stringValue ?? entry["modelId"]?.stringValue
            return Row(id: item.id, depth: item.depth, hasChildren: !item.node.children.isEmpty, type: type, role: role,
                       label: item.node.label, labelTimestamp: item.node.labelTimestamp,
                       text: text.isEmpty ? (summary ?? role ?? type) : text, isLeaf: item.id == result.leafId,
                       isOnActiveBranch: active.contains(item.id), isSilentAssistant: silent)
        }
    }

    func rows(filter: SessionTreeFilter, query: String, folded: Set<String>) -> [Row] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        var foldedDepth: Int?
        var visible: [Row] = []
        for row in entries {
            if terms.isEmpty {
                if let foldedDepth, row.depth > foldedDepth { continue }
                foldedDepth = folded.contains(row.id) ? row.depth : nil
            }
            guard matches(row, filter: filter) else { continue }
            if !terms.isEmpty {
                let text = [row.text, row.label ?? "", row.id].joined(separator: " ")
                guard terms.allSatisfy({ text.localizedStandardContains($0) }) else { continue }
            }
            visible.append(row)
        }
        return visible
    }

    private func matches(_ row: Row, filter: SessionTreeFilter) -> Bool {
        switch filter {
        case .all: return true
        case .userOnly: return row.role == "user"
        case .labeledOnly: return row.label != nil
        case .default, .noTools:
            if row.isLeaf { return true }
            let metadata = ["label", "context_edit", "custom", "model_change", "thinking_level_change", "session_info", "usage"]
            guard !metadata.contains(row.type), !row.isSilentAssistant else { return false }
            return filter != .noTools || row.role != "toolResult"
        }
    }
}

struct SessionTreeBrowserView: View {
    let window: WindowState
    let session: SessionCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var projection: SessionTreeProjection?
    @State private var filter = SessionTreeFilter.default
    @State private var query = ""
    @State private var folded: Set<String> = []
    @State private var showLabels = true
    @State private var showTimestamps = false
    @State private var status = "Loading session tree…"
    @State private var selection: String?

    var body: some View {
        let rows = projection?.rows(filter: filter, query: query, folded: folded) ?? []
        RedEyeSheetScaffold(
            symbol: "arrow.triangle.branch",
            title: "Conversation Branches",
            subtitle: "Browse all branches in this conversation. To switch the active branch or edit labels, open in Terminal."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    TextField("Search entries", text: $query)
                        .textFieldStyle(.roundedBorder)
                    Picker("Filter", selection: $filter) {
                        ForEach(SessionTreeFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .fixedSize()
                    Toggle("Labels", isOn: $showLabels)
                    Toggle("Timestamps", isOn: $showTimestamps)
                        .disabled(!showLabels)
                }

                RedEyeSheetInsetBox {
                    if rows.isEmpty {
                        Text(projection == nil ? status : "No matching entries")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(20)
                    } else {
                        List(selection: $selection) {
                            ForEach(rows) { row in
                                treeRow(row)
                                    .tag(row.id)
                                    .contextMenu { Button("Copy Entry Text") { copyToPasteboard(row.text) } }
                            }
                        }
                        .scrollContentBackground(.hidden)
                    }
                }
            }
        } footer: {
            Button("Copy Entry Text") {
                if let row = rows.first(where: { $0.id == selection }) { copyToPasteboard(row.text) }
            }
            .disabled(!rows.contains { $0.id == selection })
            Button("Unfold All") { folded.removeAll() }
                .disabled(folded.isEmpty)
            Spacer()
            Button("Open in Terminal…") { window.presentHandoff(.tree) }
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .tint(RedEyeBrand.accent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(minWidth: 700, minHeight: 460)
        .task {
            do {
                let result = try await session.loadSessionTree()
                guard !Task.isCancelled else { return }
                projection = SessionTreeProjection(result)
                selection = result.leafId
            } catch {
                if !Task.isCancelled { status = "Conversation branches unavailable. Open Pi in Terminal for the complete history." }
            }
        }
    }

    private func treeRow(_ row: SessionTreeProjection.Row) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if row.hasChildren, query.isEmpty {
                Button {
                    if folded.remove(row.id) == nil { folded.insert(row.id) }
                } label: {
                    Image(systemName: folded.contains(row.id) ? "chevron.right" : "chevron.down")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(folded.contains(row.id) ? "Unfold Branch" : "Fold Branch")
            } else {
                Color.clear.frame(width: 13, height: 12)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.role ?? row.type).font(.caption.bold())
                    if let statusLabel = row.branchStatusLabel {
                        if row.isLeaf {
                            Label(statusLabel, systemImage: "location.fill")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(RedEyeBrand.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(RedEyeBrand.accent.opacity(0.12), in: Capsule())
                        } else {
                            Text(statusLabel)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(RedEyeBrand.subtleSurface, in: Capsule())
                        }
                    }
                    if showLabels, let label = row.label { Label(label, systemImage: "tag").font(.caption) }
                    if showLabels, showTimestamps, let date = row.labelTimestamp { Text(date).font(.caption).foregroundStyle(.secondary) }
                }
                Text(verbatim: row.text).lineLimit(3)
            }
        }
        .padding(.leading, CGFloat(min(row.depth, 20)) * 12)
        .listRowBackground(row.isLeaf ? RedEyeBrand.accent.opacity(0.10) : Color.clear)
    }
}

struct ForkPickerSheet: View {
    let window: WindowState
    let session: SessionCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [ForkMessage] = []
    @State private var selection: String?
    @State private var status = "Loading messages…"
    @State private var busy = false
    @State private var binding: DisplayedBinding?

    var body: some View {
        RedEyeSheetScaffold(
            symbol: "tuningfork",
            title: "Branch from Message",
            subtitle: "Choose a message to start a new conversation branch from that point."
        ) {
            VStack(alignment: .leading, spacing: 10) {
                if !status.isEmpty {
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                RedEyeSheetInsetBox {
                    List(messages, id: \.entryId, selection: $selection) { message in
                        Text(verbatim: message.text)
                            .lineLimit(3)
                            .tag(message.entryId)
                    }
                    .scrollContentBackground(.hidden)
                    .disabled(busy)
                }
            }
        } footer: {
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(busy)
            Button("Create Branch") { Task { await fork() } }
                .buttonStyle(.borderedProminent)
                .tint(RedEyeBrand.accent)
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil || busy || !window.canModifyBinding)
        }
        .frame(width: 560, height: 420)
        .interactiveDismissDisabled(busy)
        .task {
            binding = window.bindingIdentity
            do {
                let result = try await session.loadForkMessages()
                guard !Task.isCancelled, binding == window.bindingIdentity else { return }
                messages = result
                status = result.isEmpty ? "No messages available to branch from." : ""
            } catch {
                if !Task.isCancelled { status = "Could not load messages for branching." }
            }
        }
    }

    private func fork() async {
        guard let selection, binding == window.bindingIdentity, window.canModifyBinding, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await session.fork(entryId: selection)
            dismiss()
            window.focusComposer()
        } catch {
            status = error.localizedDescription
        }
    }
}

extension WindowState {
    func exportHTML() async {
        let target = session
        let binding = bindingIdentity
        let panel = NSSavePanel()
        panel.title = "Export HTML"
        panel.nameFieldStringValue = "Conversation.html"
        panel.allowedContentTypes = [.html]
        guard panel.runModal() == .OK, let url = panel.url, bindingIdentity == binding else { return }
        await runComposerAction(on: target) { _ = try await target.exportHTML(outputPath: url.path) }
    }

    func exportActiveBranch() async {
        let target = session
        let binding = bindingIdentity
        guard canModifyBinding, let source = target.controls.sessionFile else { return }
        let panel = NSSavePanel()
        panel.title = "Export Active Branch JSONL"
        panel.nameFieldStringValue = "Active Branch.jsonl"
        if let type = UTType(filenameExtension: "jsonl") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let destination = panel.url, bindingIdentity == binding else { return }
        await runComposerAction(on: target) {
            let leaf = try await target.loadSessionTree().leafId
            guard bindingIdentity == binding, canModifyBinding else { return }
            guard let leaf else {
                composerError = "There is no active branch to export."
                return
            }
            _ = try await Task.detached(priority: .userInitiated) {
                try ActiveBranchJSONLExporter().exportActiveBranch(from: source, to: destination, leafId: leaf)
            }.value
        }
    }
}
