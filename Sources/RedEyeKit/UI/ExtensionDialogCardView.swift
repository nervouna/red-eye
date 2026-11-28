import SwiftUI

struct ExtensionDialogCardView: View {
    let dialog: PendingExtensionDialog
    let remaining: Int
    let focusRequest: Int
    let answer: (ExtensionUIResponse) -> Void
    let cancel: () -> Void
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
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Extension Needs Input", systemImage: "questionmark.bubble")
                    .font(.headline)
                Spacer()
                if remaining > 0 {
                    Text("\(remaining) more")
                        .font(.caption)
                        .padding(4)
                        .background(.quaternary, in: Capsule())
                }
            }
            requestContent
            Button("Cancel") { cancel() }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .focusable()
        .focused($focused)
        .focusSection()
        .onChange(of: focusRequest) { focused = true }
        .onExitCommand(perform: cancel)
    }

    @ViewBuilder private var requestContent: some View {
        switch dialog.request {
        case let .select(id, title, options, _):
            Text(verbatim: title)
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
        case let .confirm(id, title, message, _):
            Text(verbatim: title)
            Text(verbatim: message)
            HStack {
                Button("No") { answer(.confirmed(id: id, confirmed: false)) }
                Button("Yes") { answer(.confirmed(id: id, confirmed: true)) }
            }
        case let .input(id, title, placeholder, _):
            Text(verbatim: title)
            TextField(text: $text, prompt: Text(verbatim: placeholder ?? "")) {
                Text(verbatim: title)
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit { answer(.value(id: id, value: text)) }
            Button("Submit") { answer(.value(id: id, value: text)) }
        case let .editor(id, title, _):
            Text(verbatim: title)
            TextEditor(text: $text)
                .frame(height: 90)
                .accessibilityLabel(title)
            Button("Submit") { answer(.value(id: id, value: text)) }
        case .notify, .setStatus, .setWidget, .setTitle, .setEditorText:
            EmptyView()
        }
    }
}
