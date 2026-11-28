import SwiftUI

public struct SessionInfoInspectorView: View {
    @Bindable private var windowState: WindowState

    public init(windowState: WindowState) {
        self.windowState = windowState
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Session Info")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    inspectorSection(title: "Workspace") {
                        Text(windowState.selectedWorkspacePath ?? "Choose Workspace…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    inspectorSection(title: "Git Commits") {
                        Text("No workspace selected")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    inspectorSection(title: "Pull Requests") {
                        Text("Not checked")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    inspectorSection(title: "Context") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("—")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                            Text("Context not available")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Context not available")
                    }

                    Divider()

                    inspectorSection(title: "Session & Usage") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Draft")
                                .font(.callout)
                            Text("Idle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func inspectorSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}
