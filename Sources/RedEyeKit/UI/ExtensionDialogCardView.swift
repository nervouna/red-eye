import SwiftUI

struct ExtensionSelectOptions {
    private let values: [String]
    var showsSearch: Bool { values.count > 6 }

    var rows: [PickerOption] {
        values.indices.map { PickerOption(id: String($0), title: values[$0]) }
    }

    init(_ values: [String]) {
        self.values = values
    }

    func value(for id: String) -> String? {
        guard let index = Int(id), values.indices.contains(index) else { return nil }
        return values[index]
    }
}

struct ExtensionDialogCardView: View {
    let dialog: PendingExtensionDialog
    let remaining: Int
    let focusRequest: Int
    let answer: (ExtensionUIResponse) -> Void
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var text: String
    @State private var selectFocusRequest: Int?
    @FocusState private var focused: Bool
    @FocusState private var textFocused: Bool

    init(
        dialog: PendingExtensionDialog,
        remaining: Int,
        focusRequest: Int = 0,
        answer: @escaping (ExtensionUIResponse) -> Void,
        cancel: @escaping () -> Void
    ) {
        self.dialog = dialog
        self.remaining = remaining
        self.focusRequest = focusRequest
        self.answer = answer
        self.cancel = cancel
        if case let .editor(_, _, prefill) = dialog.request {
            _text = State(initialValue: prefill ?? "")
        } else {
            _text = State(initialValue: "")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label {
                    Text("Input Needed")
                } icon: {
                    Image(systemName: "questionmark.bubble.fill")
                        .foregroundStyle(RedEyeBrand.needsInput)
                }
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                Spacer()
                if remaining > 0 {
                    Text("\(remaining) more")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(RedEyeBrand.needsInput.opacity(0.12), in: Capsule())
                }
            }

            requestContent

            bottomActionRow
        }
        .padding(12)
        .background(RedEyeBrand.elevatedSurface, in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(RedEyeBrand.hairline, lineWidth: 1 / displayScale)
                .allowsHitTesting(false)
        }
        .tint(RedEyeBrand.needsInput)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: dialog.id)
        .focusable()
        .focused($focused)
        .focusSection()
        .onChange(of: focusRequest) {
            switch dialog.request {
            case .select: selectFocusRequest = focusRequest
            case .input, .editor: textFocused = true
            default: focused = true
            }
        }
        .onExitCommand { cancel() }
    }

    @ViewBuilder
    private var requestContent: some View {
        switch dialog.request {
        case let .select(id, title, options, _):
            Text(verbatim: title)
                .font(.callout)
            let choices = ExtensionSelectOptions(options)
            PickerOptionList(
                options: choices.rows,
                searchPrompt: choices.showsSearch ? "Search options" : nil,
                emptyMessage: "No options were provided",
                tint: RedEyeBrand.needsInput,
                maxHeight: 200,
                focusRequest: selectFocusRequest
            ) { selection in
                guard let value = choices.value(for: selection) else { return }
                answer(.value(id: id, value: value))
            } cancel: {
                cancel()
            }
        case let .confirm(_, title, message, _):
            Text(verbatim: title)
                .font(.callout.weight(.medium))
            if !message.isEmpty {
                Text(verbatim: message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        case let .input(id, title, placeholder, _):
            Text(verbatim: title)
                .font(.callout)
            TextField(text: $text, prompt: Text(verbatim: placeholder ?? "")) {
                Text(verbatim: title)
            }
            .textFieldStyle(.roundedBorder)
            .focused($textFocused)
            .onSubmit { answer(.value(id: id, value: text)) }
        case let .editor(_, title, _):
            Text(verbatim: title)
                .font(.callout)
            TextEditor(text: $text)
                .focused($textFocused)
                .font(.callout)
                .frame(height: 90)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(.quaternary, lineWidth: 1)
                )
                .accessibilityLabel(title)
        case .notify, .setStatus, .setWidget, .setTitle, .setEditorText:
            EmptyView()
        }
    }

    private var bottomActionRow: some View {
        HStack(spacing: 8) {
            Spacer()
            Button("Cancel", role: .cancel) { cancel() }
            switch dialog.request {
            case let .confirm(id, _, _, _):
                Button("No") { answer(.confirmed(id: id, confirmed: false)) }
                Button("Yes") { answer(.confirmed(id: id, confirmed: true)) }
                    .buttonStyle(.borderedProminent)
            case let .input(id, _, _, _):
                Button("Submit") { answer(.value(id: id, value: text)) }
                    .buttonStyle(.borderedProminent)
            case let .editor(id, _, _):
                Button("Submit") { answer(.value(id: id, value: text)) }
                    .buttonStyle(.borderedProminent)
            case .select, .notify, .setStatus, .setWidget, .setTitle, .setEditorText:
                EmptyView()
            }
        }
    }
}
