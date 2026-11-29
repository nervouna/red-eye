import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class TerminalHandoff {
    let plan: TerminalHandoffPlan
    private let releaseWriter: () async -> Bool
    private(set) var preparing = false
    private(set) var failed = false
    private(set) var readyCommand: String?

    init(plan: TerminalHandoffPlan, releaseWriter: @escaping () async -> Bool = { true }) {
        self.plan = plan
        self.releaseWriter = releaseWriter
        if !plan.requiresClosingGUIWriter { readyCommand = plan.commandDisplay }
    }

    func prepare() async {
        guard plan.requiresClosingGUIWriter, !preparing else { return }
        readyCommand = nil
        failed = false
        preparing = true
        defer { preparing = false }
        guard await releaseWriter() else {
            failed = true
            return
        }
        readyCommand = plan.commandDisplay
    }

    static func pauseNotice(for plan: TerminalHandoffPlan) -> String {
        "Red Eye will pause this session before handing it off to Terminal."
    }
}

struct TerminalHandoffView: View {
    let handoff: TerminalHandoff
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let plan = handoff.plan
        RedEyeSheetScaffold(
            symbol: "terminal",
            title: "Open in Terminal",
            subtitle: "Run this command in Terminal to continue with Pi."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                RedEyeSheetInsetBox {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Folder") {
                            Text(verbatim: NSString(string: plan.workingDirectory.path).abbreviatingWithTildeInPath)
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        LabeledContent("Session File") {
                            Text(verbatim: plan.sessionFile.map { NSString(string: $0.path).abbreviatingWithTildeInPath } ?? "Temporary (unsaved)")
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(12)
                }

                ForEach(plan.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(RedEyeBrand.needsInput)
                }

                if let slash = plan.operation.slashCommand {
                    Text("After Pi opens, type \(slash) to continue. Red Eye does not send it automatically.")
                        .font(.callout)
                }

                if plan.requiresClosingGUIWriter {
                    Text("\(TerminalHandoff.pauseNotice(for: plan)) Resume here only after exiting Pi in Terminal.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Group {
                    if handoff.readyCommand == nil {
                        Text(verbatim: plan.commandDisplay)
                    } else {
                        Text(verbatim: plan.commandDisplay).textSelection(.enabled)
                    }
                }
                .font(.system(size: 12.5).monospaced())
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RedEyeBrand.codeSurface, in: RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius)
                        .strokeBorder(RedEyeBrand.subtleBorder, lineWidth: 1)
                }

                if handoff.failed {
                    Text("The conversation changed before preparation finished. Close this sheet and try again.")
                        .font(.callout)
                        .foregroundStyle(RedEyeBrand.accent)
                }
            }
        } footer: {
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(handoff.preparing)
            Spacer()
            if handoff.preparing {
                ProgressView().controlSize(.small)
            }
            Button("Copy Command") { Task { await copyCommand(openTerminal: false) } }
                .disabled(handoff.preparing)
            Button("Copy & Open Terminal") { Task { await copyCommand(openTerminal: true) } }
                .buttonStyle(.borderedProminent)
                .tint(RedEyeBrand.accent)
                .keyboardShortcut(.defaultAction)
                .disabled(handoff.preparing)
        }
        .frame(width: 560)
        .interactiveDismissDisabled(handoff.preparing)
    }

    private func copyCommand(openTerminal: Bool) async {
        await handoff.prepare()
        guard let command = handoff.readyCommand else { return }
        copyToPasteboard(command)
        guard openTerminal, let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        _ = try? await NSWorkspace.shared.openApplication(at: terminal, configuration: NSWorkspace.OpenConfiguration())
    }
}

struct DiagnosticsView: View {
    let application: RedEyeApplicationState
    let generation: WorkerGeneration?
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [DiagnosticEntry] = []

    var body: some View {
        RedEyeSheetScaffold(
            symbol: "waveform.path.ecg",
            title: "Diagnostics",
            subtitle: "Recent RPC metadata only. Prompts, credentials, stderr, and tool output are excluded."
        ) {
            RedEyeSheetInsetBox {
                if entries.isEmpty {
                    Text("No diagnostic records available for this session.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(20)
                } else {
                    List(Array(entries.enumerated()), id: \.offset) { _, entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(entry.category.rawValue): \(entry.recordType)")
                                .font(.subheadline.weight(.semibold))
                            HStack(spacing: 10) {
                                Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                                if let duration = entry.durationMs {
                                    Text("\(duration.formatted()) ms")
                                }
                                if let status = entry.exitStatus {
                                    Text("Exit \(status)")
                                }
                            }
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            if !entry.summary.isEmpty {
                                Text(verbatim: entry.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollContentBackground(.hidden)
                }
            }
        } footer: {
            Button("Refresh") { Task { await refresh() } }
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .tint(RedEyeBrand.accent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 580, height: 420)
        .task { await refresh() }
    }

    private func refresh() async {
        let result = await application.diagnosticEntries(for: generation)
        if !Task.isCancelled { entries = result }
    }
}

extension WindowState {
    func presentHandoff(_ operation: TerminalHandoffOperation, directory: URL? = nil) {
        guard let flow = makeHandoff(operation, directory: directory) else {
            let action = operation.slashCommand ?? "Pi"
            terminalHandoff = "Choose an available workspace before opening \(action) in Pi Terminal."
            return
        }
        terminalHandoff = nil
        handoff = flow
        presentation = .handoff
    }

    func makeHandoff(_ operation: TerminalHandoffOperation, directory: URL? = nil) -> TerminalHandoff? {
        let target = session
        guard let workingDirectory = directory ?? target.controls.workingDirectory,
              workspaceDirectoryExists(workingDirectory) else { return nil }
        let sessionFile: URL?
        if case let .forkWorkspace(source) = operation { sessionFile = source }
        else { sessionFile = target.controls.sessionFile }
        let plan = PiCLIHandoffService().buildTerminalHandoff(
            operation: operation, workingDirectory: workingDirectory, sessionFile: sessionFile,
            executablePath: application?.executablePath ?? preferences.customPiExecutablePath ?? "pi"
        )
        let identity = bindingIdentity
        return TerminalHandoff(plan: plan) { [weak self, weak target] in
            guard let self, let target, bindingIdentity == identity else { return false }
            let writer = plan.sessionFile.flatMap { sessionRegistry.coordinator(forSessionFile: $0) } ?? target
            if writer.ownsWorker { await writer.shutdown() }
            return !writer.ownsWorker && bindingIdentity == identity
        }
    }
}
