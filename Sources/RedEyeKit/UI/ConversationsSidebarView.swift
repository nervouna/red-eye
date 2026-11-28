import SwiftUI

public struct ConversationsSidebarView: View {
    @Bindable private var windowState: WindowState
    @FocusState private var isSearchFocused: Bool

    public init(windowState: WindowState) {
        self.windowState = windowState
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Conversations")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            HStack(spacing: 8) {
                TextField("Search conversations...", text: $windowState.conversationsSearchQuery)
                    .textFieldStyle(.roundedBorder)
                    .focused($isSearchFocused)
                    .accessibilityLabel("Search conversations")

                Picker("Group by", selection: groupingBinding) {
                    ForEach(ConversationGroupingMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityLabel("Group conversations by")
            }
            .padding(.horizontal, 12)

            List {
                Section("Drafts") {
                    ForEach(filteredDrafts) { draft in
                        let isSelected = draft.handle == windowState.activeDraftHandle
                        Button {
                            windowState.selectDraft(draft.handle)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(draft.title)
                                        .font(.body)
                                        .fontWeight(isSelected ? .semibold : .regular)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text("Draft")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(draft.title), Draft")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
            .listStyle(.sidebar)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if windowState.focusTarget == .conversations {
                isSearchFocused = true
            }
        }
        .onChange(of: windowState.focusRequestCounter) { _, _ in
            if windowState.focusTarget == .conversations {
                isSearchFocused = true
            }
        }
    }

    private var filteredDrafts: [DraftConversation] {
        let query = windowState.conversationsSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return windowState.drafts
        }
        return windowState.drafts.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.text.localizedCaseInsensitiveContains(query)
        }
    }

    private var groupingBinding: Binding<ConversationGroupingMode> {
        Binding(
            get: { windowState.preferences.groupingMode },
            set: { windowState.setGroupingMode($0) }
        )
    }
}
