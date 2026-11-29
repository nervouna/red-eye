import SwiftUI

struct ExtensionDialogCardView: View {
    let dialog: PendingExtensionDialog
    let remaining: Int
    let focusRequest: Int
    let answer: (ExtensionUIResponse) -> Void
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text: String
    @FocusState private var focused: Bool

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
                Label("Extension Needs Input", systemImage: "questionmark.bubble.fill")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                if remaining > 0 {
                    Text("\(remaining) more")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
            }

            requestContent

            bottomActionRow
        }
        .padding(.vertical, 12)
        .padding(.trailing, 12)
        .padding(.leading, 15)
        .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: dialog.id)
        .focusable()
        .focused($focused)
        .focusSection()
        .onChange(of: focusRequest) { focused = true }
        .onExitCommand(perform: cancel)
    }

    @ViewBuilder
    private var requestContent: some View {
        switch dialog.request {
        case let .select(id, title, options, _):
            Text(verbatim: title)
                .font(.callout)
            Menu("Choose an Option") {
                ForEach(options.indices, id: \.self) { index in
                    Button {
                        answer(.value(id: id, value: options[index]))
                    } label: {
                        Text(verbatim: options[index])
                    }
                }
            }
            .disabled(options.isEmpty)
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
            .onSubmit { answer(.value(id: id, value: text)) }
        case let .editor(_, title, _):
            Text(verbatim: title)
                .font(.callout)
            TextEditor(text: $text)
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
