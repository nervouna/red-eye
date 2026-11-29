import SwiftUI

struct ConversationLibraryRows: View {
    let windowState: WindowState
    let sections: [LibrarySection]
    let requestRename: (LibraryConversationRow) -> Void
    let requestTrash: (LibraryConversationRow) -> Void
    @FocusState private var isListFocused: Bool
    @State private var focusedRow: LibrarySessionIdentity?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let workspaceSubtitles = SidebarWorkspaceDisambiguation.subtitles(
            in: sections,
            grouping: windowState.preferences.groupingMode,
            collapsedSectionIDs: windowState.collapsedLibrarySections
        )
        let collapsedSections = windowState.collapsedLibrarySections
        let visibleRows = sections.filter { !collapsedSections.contains($0.id) }.flatMap(\.rows)
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(sections) { section in
                        Section {
                            if !collapsedSections.contains(section.id) {
                                ForEach(section.rows) { row in
                                    rowView(row, workspaceSubtitle: workspaceSubtitles[row.id])
                                        .id(row.id)
                                }
                            }
                        } header: {
                            sectionHeader(section, isExpanded: !collapsedSections.contains(section.id))
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($isListFocused)
            .accessibilityLabel("Conversations")
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                guard let row = moveFocus(in: visibleRows, forward: press.key == .downArrow) else { return .ignored }
                scroll.scrollTo(row.id)
                return .handled
            }
            .onKeyPress(.return, phases: .down) { _ in
                guard let row = visibleRows.first(where: { $0.id == focusedRow }) else { return .ignored }
                activate(row)
                return .handled
            }
        }
        .onAppear { syncFocusedRow(in: windowState.libraryRows) }
        .onChange(of: windowState.activeDraftHandle) { syncFocusedRow(in: windowState.libraryRows) }
        .onChange(of: windowState.bindingIdentity) { syncFocusedRow(in: windowState.libraryRows) }
        .onChange(of: isListFocused) {
            if isListFocused, !visibleRows.contains(where: { $0.id == focusedRow }) {
                focusedRow = visibleRows.first?.id
            }
            windowState.libraryTarget = isListFocused ? focusedRow : nil
        }
        .onChange(of: focusedRow) { if isListFocused { windowState.libraryTarget = focusedRow } }
        .onDisappear { windowState.libraryTarget = nil }
    }

    private func moveFocus(in rows: [LibraryConversationRow], forward: Bool) -> LibraryConversationRow? {
        guard let first = rows.indices.first, let last = rows.indices.last else { return nil }
        let next: Int
        if let current = rows.firstIndex(where: { $0.id == focusedRow }) {
            next = forward ? min(current + 1, last) : max(current - 1, first)
        } else {
            next = forward ? first : last
        }
        let row = rows[next]
        focusedRow = row.id
        return row
    }

    private func syncFocusedRow(in rows: [LibraryConversationRow]) {
        focusedRow = windowState.displayedRowIdentity(in: rows)
    }

    private func activate(_ row: LibraryConversationRow) {
        isListFocused = true
        focusedRow = row.id
        Task {
            await windowState.activateLibraryRow(row)
            if !windowState.isSelected(row) {
                syncFocusedRow(in: windowState.libraryRows)
            }
        }
    }

    private func sectionHeader(_ section: LibrarySection, isExpanded: Bool) -> some View {
        let attentionCount = section.rows.count { $0.status == .needsInput }
        return Button {
            if isExpanded { windowState.collapsedLibrarySections.insert(section.id) }
            else { windowState.collapsedLibrarySections.remove(section.id) }
        } label: {
            HStack(spacing: 5) {
                Text(section.title)
                    .lineLimit(1)
                Text(section.rows.count.formatted())
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                Spacer(minLength: 4)
                if attentionCount > 0 {
                    Text("\(attentionCount) needs you")
                        .foregroundStyle(RedEyeBrand.needsInput)
                }
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }

    private func rowView(_ row: LibraryConversationRow, workspaceSubtitle: String?) -> some View {
        let isSelected = windowState.isSelected(row)
        let hasKeyboardFocus = isListFocused && focusedRow == row.id
        let card = RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(row.title)
                    .font(.subheadline)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if row.lastUpdated != .distantPast {
                    TimelineView(.periodic(from: row.lastUpdated, by: 60)) { context in
                        Text(CompactRelativeTimeFormatter.format(row.lastUpdated, now: context.date))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .fixedSize()
                }
                statusIndicator(for: row)
            }
            if let workspaceSubtitle {
                Text(verbatim: workspaceSubtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, workspaceSubtitle == nil ? 0 : 3)
        .padding(.horizontal, 6)
        .frame(minHeight: RedEyeMetrics.controlHeight)
        .background {
            if isSelected {
                card.fill(RedEyeBrand.sidebarSelectedCard)
                    .shadow(color: .black.opacity(0.09), radius: 2, y: 1)
            }
        }
        .overlay {
            if hasKeyboardFocus {
                card.strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { activate(row) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction { activate(row) }
        .accessibilityHint(row.isEphemeral ? "Unsaved" : "")
        .help(row.workingDirectory?.path ?? row.title)
        .contextMenu { rowActions(row) }
    }

    @ViewBuilder
    private func statusIndicator(for row: LibraryConversationRow) -> some View {
        switch ConversationsSidebarView.statusBadge(for: row) {
        case .missingFile:
            ConversationStatusSymbol(symbol: "exclamationmark.triangle.fill", color: .secondary, label: "Missing File")
        case .needsInput:
            HStack(spacing: 4) {
                Circle()
                    .fill(RedEyeBrand.needsInput)
                    .frame(width: 6, height: 6)
                Text("Needs you")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(RedEyeBrand.needsInput)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RedEyeBrand.needsInput.opacity(0.12), in: Capsule())
            .accessibilityLabel("Needs Input")
            .help("Needs Input")
        case .working:
            WorkingActivityDot(reduceMotion: reduceMotion)
                .accessibilityLabel("Working")
                .help("Working")
        case .interrupted:
            ConversationStatusSymbol(symbol: "exclamationmark.circle.fill", color: RedEyeBrand.accent, label: "Interrupted")
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder private func rowActions(_ row: LibraryConversationRow) -> some View {
        Button(row.isPinned ? "Unpin" : "Pin") { windowState.togglePin(row) }
        if row.isMissingFile {
            Button("Locate…") { windowState.locateMissingPin(row) }
        } else {
            Button("Rename…") {
                requestRename(row)
            }
            .disabled(!row.hasActiveWorker && row.sessionFile == nil)
            if row.sessionFile != nil {
                Button("Reveal in Finder") { windowState.revealLibraryFile(row) }
                Button("Move to Trash…", role: .destructive) { requestTrash(row) }
                    .disabled(row.hasActiveWorker)
            }
        }
    }
}

private struct WorkingActivityDot: View {
    let reduceMotion: Bool
    @State private var pulsing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(RedEyeBrand.working.opacity(pulsing ? 0.18 : 0.32))
                .frame(width: 12, height: 12)
            Circle()
                .fill(RedEyeBrand.working)
                .frame(width: 6, height: 6)
        }
        .frame(width: 14, height: 14)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
    }
}
