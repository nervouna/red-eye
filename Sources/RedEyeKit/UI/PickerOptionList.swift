import AppKit
import SwiftUI

struct PickerOption: Identifiable {
    let id: String
    let title: String
    var group: String?
    var subtitle: String?

    static func matching(_ options: [Self], query: String) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return options }
        return options.filter { option in
            let text = "\(option.title) \(option.group ?? "") \(option.subtitle ?? "")"
            return words.allSatisfy { word in
                text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) != nil
            }
        }
    }

    static func moving(in options: [Self], from id: String?, by delta: Int) -> String? {
        let current = options.firstIndex { $0.id == id }
        guard let next = CompletionNavigation.move(current: current, count: options.count, delta: delta) else { return nil }
        return options[next].id
    }
}

struct PickerOptionList: View {
    let options: [PickerOption]
    var selectedID: String?
    var searchPrompt: String?
    var emptyMessage = "No choices available"
    var tint = RedEyeBrand.accent
    var maxHeight: CGFloat = 260
    var focusRequest: Int?
    let choose: (String) -> Void
    let cancel: () -> Void
    @State private var query = ""
    @State private var highlightedID: String?
    @FocusState private var listFocused: Bool

    var body: some View {
        let matches = PickerOption.matching(options, query: query)
        VStack(alignment: .leading, spacing: 8) {
            if let searchPrompt {
                PickerSearchField(text: $query, prompt: searchPrompt, focusRequest: focusRequest) { action in
                    handle(action, matches: PickerOption.matching(options, query: query))
                } cancel: {
                    cancel()
                }
                .frame(height: 24)
            }
            if matches.isEmpty {
                Text(query.isEmpty ? emptyMessage : "No matches")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else if searchPrompt == nil {
                rows(matches)
                    .focusable()
                    .focused($listFocused)
                    .accessibilityLabel("Options")
                    .onMoveCommand { direction in
                        if direction == .up { _ = handle(.moveUp, matches: matches) }
                        if direction == .down { _ = handle(.moveDown, matches: matches) }
                    }
                    .onKeyPress(.return) { handle(.accept, matches: matches) ? .handled : .ignored }
            } else {
                rows(matches)
            }
        }
        .onExitCommand { cancel() }
        .onChange(of: focusRequest) {
            if searchPrompt == nil, focusRequest != nil { listFocused = true }
        }
        .onChange(of: query) { highlightedID = nil }
    }

    private func rows(_ matches: [PickerOption]) -> some View {
        let activeID = activeOption(in: matches)?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(matches.enumerated()), id: \.element.id) { index, option in
                        if let group = option.group, index == 0 || matches[index - 1].group != group {
                            Text(verbatim: group)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.horizontal, 8)
                                .padding(.top, index == 0 ? 2 : 8)
                                .padding(.bottom, 2)
                        }
                        row(option, highlighted: option.id == activeID)
                            .id(option.id)
                    }
                }
            }
            .frame(maxHeight: maxHeight)
            .onChange(of: activeID, initial: true) {
                if let activeID { proxy.scrollTo(activeID) }
            }
        }
    }

    private func row(_ option: PickerOption, highlighted: Bool) -> some View {
        let selected = option.id == selectedID
        return Button { choose(option.id) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: option.title).lineLimit(2)
                    if let subtitle = option.subtitle {
                        Text(verbatim: subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                }
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .buttonStyle(PickerRowStyle(tint: tint, highlighted: highlighted))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func activeOption(in matches: [PickerOption]) -> PickerOption? {
        if let current = matches.first(where: { $0.id == (highlightedID ?? selectedID) }) { return current }
        return searchPrompt != nil || listFocused ? matches.first : nil
    }

    private func handle(_ action: CompletionKeyAction, matches: [PickerOption]) -> Bool {
        let current = activeOption(in: matches)
        switch action {
        case .moveUp:
            highlightedID = PickerOption.moving(in: matches, from: current?.id, by: -1)
        case .moveDown:
            highlightedID = PickerOption.moving(in: matches, from: current?.id, by: 1)
        case .accept:
            guard let option = current ?? matches.first else { return false }
            choose(option.id)
        }
        return true
    }
}

private struct PickerRowStyle: ButtonStyle {
    let tint: Color
    let highlighted: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let surface = highlighted ? tint.opacity(0.14) : RedEyeBrand.subtleSurface
        return configuration.label
            .background(highlighted || hovering || configuration.isPressed ? surface : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
            .onHover { hovering = $0 }
    }
}

private struct PickerSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let focusRequest: Int?
    let key: (CompletionKeyAction) -> Bool
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> SearchField {
        let field = SearchField()
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: SearchField, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = text
        }
        if field.focusRequest != focusRequest { field.focusRequest = focusRequest }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: PickerSearchField

        init(_ parent: PickerSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField,
                  (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                return parent.key(.moveUp)
            case #selector(NSResponder.moveDown(_:)):
                return parent.key(.moveDown)
            case #selector(NSResponder.insertNewline(_:)):
                _ = parent.key(.accept)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.cancel()
                return true
            default:
                return false
            }
        }
    }

    final class SearchField: NSSearchField {
        var focusRequest: Int? { didSet { claimFocus() } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            claimFocus()
        }

        private func claimFocus() {
            guard let focusRequest, window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.focusRequest == focusRequest, let window else { return }
                window.makeFirstResponder(self)
            }
        }
    }
}
