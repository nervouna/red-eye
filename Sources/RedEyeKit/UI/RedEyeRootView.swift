import SwiftUI

public struct RedEyeRootView: View {
    @State private var draftText: String

    public init(draftText: String = "") {
        _draftText = State(initialValue: draftText)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Red Eye")
                .font(.title2)
                .fontWeight(.semibold)
            TextEditor(text: $draftText)
                .font(.body)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding()
        .frame(minWidth: 480, minHeight: 320)
        .navigationTitle("Red Eye")
    }
}
