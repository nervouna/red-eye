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
}

struct TerminalHandoffView: View {
    let handoff: TerminalHandoff
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let plan = handoff.plan
        VStack(alignment: .leading, spacing: 12) {
            Text("Terminal Handoff").font(.headline)
            LabeledContent("Working Directory", value: plan.workingDirectory.path)
            LabeledContent("Session File", value: plan.sessionFile?.path ?? "None")
            ForEach(plan.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let slash = plan.operation.slashCommand {
                Text("After Pi opens, enter \(slash) in Pi. Red Eye does not send it for you.")
            }
            if plan.requiresClosingGUIWriter {
                Text("Red Eye will stop the active work and close its writer before copying the command. Resume in Red Eye only after exiting Pi in Terminal.")
                    .foregroundStyle(.secondary)
            }
            Group {
                if handoff.readyCommand == nil { Text(verbatim: plan.commandDisplay) }
                else { Text(verbatim: plan.commandDisplay).textSelection(.enabled) }
            }
                .font(.body.monospaced())
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            if handoff.failed { Text("The conversation changed. Close this sheet and try again.").foregroundStyle(.red) }
            HStack {
                Button("Close") { dismiss() }.disabled(handoff.preparing)
                Spacer()
                if handoff.preparing { ProgressView().controlSize(.small) }
                Button("Copy Command") { Task { await copyCommand(openTerminal: false) } }
                Button("Copy and Open Terminal") { Task { await copyCommand(openTerminal: true) } }
            }
            .disabled(handoff.preparing)
        }
        .padding(20)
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
        VStack(alignment: .leading, spacing: 10) {
            Text("Diagnostics").font(.headline)
            Text("Recent RPC metadata only. Prompts, credentials, stderr and tool output are not included.")
                .foregroundStyle(.secondary)
            if entries.isEmpty { Text("No diagnostic records available for this worker.") }
            else {
                List(Array(entries.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(entry.category.rawValue): \(entry.recordType)").font(.headline)
                        HStack {
                            Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                            if let duration = entry.durationMs { Text("\(duration.formatted()) ms") }
                            if let status = entry.exitStatus { Text("Exit \(status)") }
                        }
                        .font(.caption)
                        if !entry.summary.isEmpty { Text(verbatim: entry.summary).font(.caption) }
                    }
                }
            }
            HStack {
                Button("Refresh") { Task { await refresh() } }
                Spacer()
                Button("Done") { dismiss() }
            }
        }
        .padding(16)
        .frame(width: 580, height: 400)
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
