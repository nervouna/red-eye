import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
public final class RedEyeApplicationState {
    public static let shared = RedEyeApplicationState()
    public let registry: SessionRegistry
    private let launch: LaunchConfiguration
    @ObservationIgnored weak var keyWindow: WindowState?
    var settingsTab = SettingsTab.general
    var historyRoots: [String]

    private init() {
        let preferences = PreferencesStore().load()
        historyRoots = preferences.extraSessionRoots
        let configuration = LaunchConfiguration(executablePath: preferences.customPiExecutablePath)
        launch = configuration
        registry = SessionRegistry { directory, mode in
            try await configuration.makeWorker(directory: directory, mode: mode)
        }
    }

    var executablePath: String? {
        get { launch.executablePath }
        set { launch.executablePath = newValue }
    }

    var trust: LaunchTrust {
        get { launch.trust }
        set { launch.trust = newValue }
    }

    var offline: Bool {
        get { launch.offline }
        set { launch.offline = newValue }
    }

    func resolvePi() async throws -> ResolvedPiExecutable {
        try await launch.resolve()
    }

    func diagnosticEntries(for generation: WorkerGeneration?) async -> [DiagnosticEntry] {
        guard let generation else { return [] }
        return await launch.diagnosticEntries(for: generation)
    }
}

@MainActor
@Observable
private final class LaunchConfiguration {
    var executablePath: String?
    var trust = LaunchTrust.default
    var offline = UserDefaults.standard.bool(forKey: "offlineLaunch") {
        didSet { UserDefaults.standard.set(offline, forKey: "offlineLaunch") }
    }
    @ObservationIgnored private lazy var resolver = PiExecutableResolver()
    @ObservationIgnored private var workers: [WorkerGeneration: WeakWorker] = [:]
    @ObservationIgnored private var archivedLogs: [WorkerGeneration: [DiagnosticEntry]] = [:]

    init(executablePath: String?) {
        self.executablePath = executablePath
    }

    func resolve() async throws -> ResolvedPiExecutable {
        try await resolver.resolve(executableURL: executablePath.map { URL(fileURLWithPath: $0) })
    }

    func diagnosticEntries(for generation: WorkerGeneration) async -> [DiagnosticEntry] {
        if let worker = workers[generation]?.worker { return await worker.diagnostics.entries }
        return archivedLogs[generation] ?? []
    }

    func makeWorker(directory: URL, mode: PiWorkerLaunchOptions.SessionMode) async throws -> any PiRPCWorkerClient {
        let executable = try await resolve()
        try Task.checkCancellation()
        let override = trust.override
        let mode = mode == .newPersistent && LaunchIntent.temporary ? .ephemeral : mode
        let worker = try PiRPCWorker(options: PiWorkerLaunchOptions(
            executableURL: executable.executableURL, workingDirectoryURL: directory,
            sessionMode: mode, trustOverride: override, offline: offline
        ))
        trust = .default
        workers = workers.filter { $0.value.worker != nil }
        workers[worker.generation] = WeakWorker(worker: worker)
        return DiagnosedWorker(worker: worker) { [weak self] generation, entries in
            self?.archive(generation, entries: entries)
        }
    }

    private func archive(_ generation: WorkerGeneration, entries: [DiagnosticEntry]) {
        workers[generation] = nil
        archivedLogs[generation] = entries
        if archivedLogs.count > 8, let oldest = archivedLogs.keys.min() { archivedLogs[oldest] = nil }
    }

    private struct WeakWorker {
        weak var worker: PiRPCWorker?
    }
}

private final class DiagnosedWorker: PiRPCWorkerClient {
    private let worker: PiRPCWorker
    private let archive: @MainActor @Sendable (WorkerGeneration, [DiagnosticEntry]) -> Void

    init(worker: PiRPCWorker, archive: @MainActor @Sendable @escaping (WorkerGeneration, [DiagnosticEntry]) -> Void) {
        self.worker = worker
        self.archive = archive
    }

    deinit {
        let worker = self.worker
        let archive = self.archive
        Task { await archive(worker.generation, worker.diagnostics.entries) }
    }

    var generation: WorkerGeneration { worker.generation }
    var events: AsyncStream<PiRPCWorkerEvent> { worker.events }

    func send(_ command: PiRPCCommand, timeout: Duration?) async throws -> PiRPCResponse {
        try await worker.send(command, timeout: timeout)
    }

    func sendExtensionUIResponse(_ response: ExtensionUIResponse) async throws {
        try await worker.sendExtensionUIResponse(response)
    }

    func shutdown() async { await worker.shutdown() }
}

enum LaunchIntent {
    @TaskLocal static var temporary = false
}

enum LaunchTrust: String, CaseIterable, Identifiable {
    case `default` = "Use Pi Default"
    case approve = "Approve Next Launch"
    case noApprove = "Do Not Approve Next Launch"

    var id: Self { self }
    var override: PiWorkerLaunchOptions.TrustOverride {
        switch self {
        case .default: .default
        case .approve: .approve
        case .noApprove: .noApprove
        }
    }
}

enum SettingsTab: String {
    case general, defaults, shortcuts, trust
}

public struct RedEyeAppearanceModifier: ViewModifier {
    @AppStorage("appearance") private var appearance = "System"

    public init() {}

    public func body(content: Content) -> some View {
        content.preferredColorScheme(scheme)
    }

    private var scheme: ColorScheme? {
        switch appearance {
        case "Light": .light
        case "Dark": .dark
        default: nil
        }
    }
}

public struct SettingsView: View {
    @Bindable private var application: RedEyeApplicationState
    @AppStorage("appearance") private var appearance = "System"
    @State private var versionStatus: String?
    @State private var checkingVersion = false
    @State private var authPresented = false
    @State private var handoff: SettingsHandoff?
    @State private var packageAction: String?
    @State private var packageSource = ""

    public init(application: RedEyeApplicationState) { self.application = application }

    public var body: some View {
        TabView(selection: $application.settingsTab) {
            general.tabItem { Label("General", systemImage: "gear") }.tag(SettingsTab.general)
            PiDefaultsView(session: application.keyWindow?.session)
                .tabItem { Label("Pi Settings & Defaults", systemImage: "slider.horizontal.3") }.tag(SettingsTab.defaults)
            KeyboardShortcutsView().tabItem { Label("Shortcuts", systemImage: "keyboard") }.tag(SettingsTab.shortcuts)
            administration.tabItem { Label("Trust & Administration", systemImage: "lock.shield") }.tag(SettingsTab.trust)
        }
        .frame(width: 650, height: 470)
        .modifier(RedEyeAppearanceModifier())
        .sheet(isPresented: $authPresented) {
            AuthStatusView(application: application, directory: administrationDirectory,
                           provider: application.keyWindow?.session.selectedModel?["provider"]?.stringValue)
        }
        .sheet(item: $handoff) { item in TerminalHandoffView(handoff: item.handoff) }
        .alert("Package Source", isPresented: Binding(get: { packageAction != nil }, set: { if !$0 { packageAction = nil } })) {
            TextField("Package source", text: $packageSource)
            Button("Continue") {
                let source = packageSource.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !source.isEmpty, !source.hasPrefix("-") else { return }
                present(packageAction == "install" ? .install(source: source) : .remove(source: source))
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var general: some View {
        Form {
            Section("Appearance") {
                Picker("Color Scheme", selection: $appearance) {
                    ForEach(["System", "Light", "Dark"], id: \.self) { Text($0).tag($0) }
                }
            }
            Section("Pi Executable") {
                Text(application.executablePath ?? "Find Pi on PATH").textSelection(.enabled)
                HStack {
                    Button("Choose Executable…") { chooseExecutable() }
                    Button("Use PATH") { setExecutable(nil) }.disabled(application.executablePath == nil)
                    Button("Check Version") { Task { await checkVersion() } }.disabled(checkingVersion)
                }
                if let versionStatus { Text(versionStatus).foregroundStyle(.secondary) }
            }
            Section("Additional History Folders") {
                ForEach(application.historyRoots, id: \.self) { path in
                    HStack {
                        Text(verbatim: path).lineLimit(1).truncationMode(.middle).help(path)
                        Spacer()
                        Button("Remove") { setRoots(application.historyRoots.filter { $0 != path }) }
                    }
                }
                Button("Add History Folder…") {
                    guard let url = chooseDirectory(title: "Add History Folder") else { return }
                    let path = LibrarySessionIdentity.canonicalPath(for: url)
                    if !application.historyRoots.contains(path) { setRoots(application.historyRoots + [path]) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var administration: some View {
        Form {
            Section("Next Worker Launch") {
                Picker("Project Trust", selection: $application.trust) {
                    ForEach(LaunchTrust.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Offline Launch", isOn: $application.offline)
                Text("Offline disables Pi's startup network operations; it does not sandbox tools or providers.")
                    .foregroundStyle(.secondary)
                Button("Check Auth Status (No Secrets)…") { authPresented = true }
            }
            Section("Pi Terminal") {
                ForEach(TerminalHandoffAction.allCases, id: \.self) { action in
                    Button("/\(action.rawValue)") { present(action.operation) }
                }
                Button("pi install…") { packageAction = "install"; packageSource = "" }
                Button("pi remove…") { packageAction = "remove"; packageSource = "" }
                Button("pi update") { present(.update) }
            }
        }
        .formStyle(.grouped)
    }

    private var administrationDirectory: URL {
        application.keyWindow?.session.controls.workingDirectory ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private func present(_ operation: TerminalHandoffOperation) {
        if let window = application.keyWindow, window.session.controls.workingDirectory != nil {
            let flow = window.makeHandoff(operation)
            if let flow { handoff = SettingsHandoff(handoff: flow) }
        } else {
            let plan = PiCLIHandoffService().buildTerminalHandoff(operation: operation, workingDirectory: administrationDirectory,
                                                                sessionFile: nil, executablePath: application.executablePath ?? "pi")
            handoff = SettingsHandoff(handoff: TerminalHandoff(plan: plan))
        }
    }

    private func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Choose Pi Executable"
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK { setExecutable(panel.url?.path) }
    }

    private func setExecutable(_ path: String?) {
        application.executablePath = path
        versionStatus = nil
        updatePreferences { $0.customPiExecutablePath = path }
    }

    private func setRoots(_ paths: [String]) {
        application.historyRoots = paths
        updatePreferences { $0.extraSessionRoots = paths }
    }

    private func updatePreferences(_ update: (inout AppPreferences) -> Void) {
        if let window = application.keyWindow {
            update(&window.preferences)
            window.persistPreferences()
        } else {
            let store = PreferencesStore()
            var preferences = store.load()
            update(&preferences)
            try? store.save(preferences)
        }
    }

    private func checkVersion() async {
        let path = application.executablePath
        checkingVersion = true
        defer { checkingVersion = false }
        do {
            let resolved = try await application.resolvePi()
            guard application.executablePath == path else { return }
            let version = resolved.version
            versionStatus = "Pi \(version.major).\(version.minor).\(version.patch) at \(resolved.executableURL.path)"
        } catch {
            if application.executablePath == path { versionStatus = error.localizedDescription }
        }
    }
}

private struct SettingsHandoff: Identifiable {
    let id = UUID()
    let handoff: TerminalHandoff
}

private struct PiDefaultsView: View {
    let session: SessionCoordinator?
    @State private var catalogPresented = false
    @State private var project = false
    @State private var status = ""
    @State private var editable = false
    @State private var loaded: [String: JSONValue] = [:]
    @State private var provider = ""
    @State private var model = ""
    @State private var thinking = ""
    @State private var enabledModels = ""
    @State private var steering = ""
    @State private var followUp = ""
    @State private var compaction = ""
    @State private var retry = ""

    private var directory: URL? { session?.controls.workingDirectory }

    private var scope: PiSettingsScope {
        if project, let directory { return .project(workingDirectory: directory) }
        return .global
    }

    var body: some View {
        Form {
            Picker("Scope", selection: $project) {
                Text("Global").tag(false)
                if directory != nil { Text("Project").tag(true) }
            }
            Text(PiSettingsStore.settingsURL(for: scope).path).textSelection(.enabled).font(.caption)
            Text("Defaults apply on the next Pi launch, not to workers already running.").foregroundStyle(.secondary)
            Group {
                TextField("Default Provider", text: $provider, prompt: Text("Inherit"))
                TextField("Default Model", text: $model, prompt: Text("Inherit"))
                choice("Default Thinking", value: $thinking, choices: ["off", "minimal", "low", "medium", "high", "xhigh", "max"])
                TextField("Enabled Models", text: $enabledModels, prompt: Text("One pattern per line, in cycle order"), axis: .vertical)
                    .lineLimit(3...5)
                Button("Choose from Current Pi Model Catalog…") { catalogPresented = true }
                    .disabled(session?.controls.workerPhase != .ready)
                choice("Steering Delivery", value: $steering, choices: ["one-at-a-time", "all"])
                choice("Follow-up Delivery", value: $followUp, choices: ["one-at-a-time", "all"])
                choice("Auto-Compaction", value: $compaction, choices: ["Enabled", "Disabled"])
                choice("Auto-Retry", value: $retry, choices: ["Enabled", "Disabled"])
            }
            .disabled(!editable)
            HStack {
                Button("Save Defaults") { save() }.disabled(!editable)
                Button("Reload") { load() }
                Button("Open Raw settings.json in Editor") {
                    let file = PiSettingsStore.settingsURL(for: scope)
                    guard FileManager.default.fileExists(atPath: file.path) else {
                        status = "No settings file yet. Save a setting to create it."
                        return
                    }
                    if !NSWorkspace.shared.open(file) { status = "No editor could open settings.json." }
                }
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
        }
        .formStyle(.grouped)
        .task(id: scope) { load() }
        .sheet(isPresented: $catalogPresented) {
            if let session { ScopedModelsPicker(session: session, patterns: $enabledModels) }
        }
    }

    private func choice(_ label: String, value: Binding<String>, choices: [String]) -> some View {
        Picker(label, selection: value) {
            Text("Inherit").tag("")
            ForEach(choices, id: \.self) { Text($0).tag($0) }
            if !value.wrappedValue.isEmpty, !choices.contains(value.wrappedValue) {
                Text(value.wrappedValue).tag(value.wrappedValue)
            }
        }
    }

    private func load() {
        let result = PiSettingsStore().load(scope: scope)
        switch result {
        case .missing:
            apply([:])
            status = "No settings file in this scope."
        case let .loaded(_, object):
            apply(object)
            status = ""
        case .requiresExternalEditor:
            editable = false
            status = "This settings file could not be read. Edit it externally."
        }
    }

    private func apply(_ object: [String: JSONValue]) {
        loaded = object
        editable = true
        provider = object["defaultProvider"]?.stringValue ?? ""
        model = object["defaultModel"]?.stringValue ?? ""
        thinking = object["defaultThinkingLevel"]?.stringValue ?? ""
        enabledModels = object["enabledModels"]?.arrayValue?.compactMap(\.stringValue).joined(separator: "\n") ?? ""
        steering = object["steeringMode"]?.stringValue ?? ""
        followUp = object["followUpMode"]?.stringValue ?? ""
        compaction = enabledText(object["compaction"]?["enabled"]?.boolValue)
        retry = enabledText(object["retry"]?["enabled"]?.boolValue)
    }

    private func enabledText(_ value: Bool?) -> String {
        guard let value else { return "" }
        return value ? "Enabled" : "Disabled"
    }

    private func save() {
        var patch = PiSettingsPatch(
            defaultProvider: stringPatch(provider, key: "defaultProvider"), defaultModel: stringPatch(model, key: "defaultModel"),
            defaultThinkingLevel: stringPatch(thinking, key: "defaultThinkingLevel"),
            steeringMode: stringPatch(steering, key: "steeringMode"), followUpMode: stringPatch(followUp, key: "followUpMode")
        )
        let patterns = enabledModels.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let previous = loaded["enabledModels"]?.arrayValue?.compactMap(\.stringValue) ?? []
        if patterns != previous { patch.enabledModels = patterns.isEmpty ? .remove : .set(patterns) }
        do {
            let store = PiSettingsStore()
            let file = PiSettingsStore.settingsURL(for: scope)
            if !updateEnabled(compaction, key: "compaction", file: file, patch: &patch) { return }
            if !updateEnabled(retry, key: "retry", file: file, patch: &patch) { return }
            switch try store.update(scope: scope, patch: patch) {
            case let .updated(_, object):
                apply(object)
                status = "Saved. Changes apply on the next launch."
            case .requiresExternalEditor:
                status = "Could not safely edit this file. Open it in an editor."
            }
        } catch {
            status = "Could not save settings.json."
        }
    }

    private func stringPatch(_ value: String, key: String) -> PiSettingsPatchValue<String> {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == (loaded[key]?.stringValue ?? "") { return .unchanged }
        return trimmed.isEmpty ? .remove : .set(trimmed)
    }

    private func updateEnabled(_ value: String, key: String, file: URL, patch: inout PiSettingsPatch) -> Bool {
        guard value != enabledText(loaded[key]?["enabled"]?.boolValue) else { return true }
        guard !value.isEmpty else {
            status = "To inherit \(key), remove its enabled setting in the raw editor at \(file.lastPathComponent)."
            return false
        }
        patch.additionalUpdates[key] = .set(.object(["enabled": .bool(value == "Enabled")]))
        return true
    }
}

private struct ScopedModelsPicker: View {
    let session: SessionCoordinator
    @Binding var patterns: String
    @Environment(\.dismiss) private var dismiss
    @State private var models: [ModelOption] = []
    @State private var query = ""
    @State private var status = "Loading models…"
    @State private var selected: [String] = []

    var body: some View {
        let selection = Set(selected)
        let filtered = models.filter { query.isEmpty || $0.id.localizedStandardContains(query) || $0.label.localizedStandardContains(query) }
        VStack(alignment: .leading, spacing: 10) {
            Text("Scoped Models").font(.headline)
            Text("Choose exact model IDs. Reorder them or add patterns in the Enabled Models field before saving.")
                .foregroundStyle(.secondary)
            TextField("Filter models", text: $query)
            if models.isEmpty { Text(status) }
            List(filtered) { model in
                Button {
                    if selection.contains(model.id) { selected.removeAll { $0 == model.id } }
                    else { selected.append(model.id) }
                } label: {
                    HStack {
                        Text(model.label)
                        Spacer()
                        if selection.contains(model.id) { Image(systemName: "checkmark") }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection.contains(model.id) ? .isSelected : [])
            }
            HStack {
                Menu("Add Provider") {
                    ForEach(Set(models.map(\.provider)).sorted(), id: \.self) { provider in
                        Button(provider) { add(models.filter { $0.provider == provider }) }
                    }
                }
                .disabled(models.isEmpty)
                Button("Add All") { add(models) }.disabled(models.isEmpty)
                Button("Clear") { selected.removeAll() }.disabled(selected.isEmpty)
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Use Selection") {
                    patterns = selected.joined(separator: "\n")
                    dismiss()
                }
            }
        }
        .padding(16)
        .frame(width: 590, height: 415)
        .task {
            selected = patterns.split(whereSeparator: \.isNewline).map(String.init)
            do {
                let loaded = try await session.loadAvailableModels().compactMap(ModelOption.init)
                guard !Task.isCancelled else { return }
                models = loaded
                status = "No models available in this worker."
            } catch {
                if !Task.isCancelled { status = "Could not load models from the current worker." }
            }
        }
    }

    private func add(_ models: [ModelOption]) {
        var keys = Set(selected)
        for model in models where keys.insert(model.id).inserted { selected.append(model.id) }
    }
}

public struct KeyboardShortcutsView: View {
    @State private var report: KeybindingsImportReport?
    @State private var query = ""
    @State private var error: String?
    @State private var showConflicts = false

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pi 1.7.0 Actions").font(.headline)
            Text("Import is read-only. Terminal bindings do not replace Red Eye's macOS menu shortcuts.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Filter Actions", text: $query)
                Button("Read keybindings.json") { importBindings() }
                Button("Conflicts (\(report?.conflicts.count ?? 0))") { showConflicts = true }.disabled(report == nil)
            }
            if let error { Text(error).foregroundStyle(.secondary) }
            List {
                ForEach(PiKeybindingsImporter.defaultCatalog.filter { query.isEmpty || $0.id.localizedStandardContains(query) }) { action in
                    LabeledContent(action.id, value: description(for: action))
                }
            }
            .sheet(isPresented: $showConflicts) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Shortcut Conflicts").font(.headline)
                    if let report {
                        if report.conflicts.isEmpty { Text("No conflicts in the imported Pi actions.") }
                        ForEach(report.conflicts, id: \.chord) { conflict in
                            LabeledContent(conflict.chord.displayString, value: conflict.actionIds.joined(separator: ", "))
                        }
                        if !report.unknownActionIds.isEmpty {
                            Text("Unknown actions: \(report.unknownActionIds.count)")
                        }
                    }
                    Button("Done") { showConflicts = false }
                }
                .padding(16)
                .frame(minWidth: 450)
            }
        }
        .padding(16)
        .frame(minWidth: 580, minHeight: 380)
    }

    private func description(for action: KeybindingActionDescriptor) -> String {
        if let binding = report?.bindings.first(where: { $0.actionId == action.id }) {
            if binding.status == .disabled { return "Disabled in Pi" }
            let chords = binding.effectiveMacShortcuts.map(\.displayString)
            if chords.isEmpty, binding.rawBindings != nil { return "Terminal only" }
            if !chords.isEmpty { return chords.joined(separator: ", ") }
        }
        let defaults = action.defaultMacShortcuts.map(\.displayString)
        return defaults.isEmpty ? "No Mac shortcut" : defaults.joined(separator: ", ")
    }

    private func importBindings() {
        let folder = PiSettingsStore.settingsURL(for: .global).deletingLastPathComponent()
        do {
            report = try PiKeybindingsImporter().importKeybindings(from: folder.appending(path: "keybindings.json"))
            error = nil
        } catch {
            report = nil
            self.error = "Pi keybindings.json could not be read."
        }
    }
}

struct AuthStatusView: View {
    let application: RedEyeApplicationState
    let directory: URL
    @State var provider: String?
    @State private var status: String?
    @State private var request: Int?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pi Auth Status").font(.headline)
            Text("Check provider readiness without reading, printing or refreshing credentials.").foregroundStyle(.secondary)
            TextField("Provider", text: Binding(get: { provider ?? "" }, set: { provider = $0 }))
            if let status { Text(status) }
            HStack {
                Button("Check Status") { request = (request ?? 0) + 1 }
                    .disabled(provider?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
                Spacer()
                Button("Done") { dismiss() }
            }
        }
        .padding(16)
        .frame(width: 420)
        .task(id: request) {
            guard request != nil else { return }
            let provider = self.provider
            status = "Checking…"
            do {
                let executable = try await application.resolvePi()
                let readiness = try await PiAuthStatus.check(executable: executable.executableURL, directory: directory,
                                                             provider: provider, model: nil)
                guard !Task.isCancelled else { return }
                switch readiness {
                case .ready: status = "Ready"
                case .notReady: status = "Not ready. Sign in or check the credential configuration in Pi."
                case .invalid: status = "Invalid provider or configuration."
                }
            } catch {
                if !Task.isCancelled { status = "Could not check Pi auth status." }
            }
        }
    }
}

@MainActor
func chooseDirectory(title: String) -> URL? {
    let panel = NSOpenPanel()
    panel.title = title
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    return panel.runModal() == .OK ? panel.url : nil
}

extension TerminalHandoffAction {
    var operation: TerminalHandoffOperation {
        switch self {
        case .login: .login
        case .logout: .logout
        case .import: .importSession
        case .share: .share
        case .bug: .bug
        case .trust: .trust
        case .reload: .reload
        case .mcp: .mcpManager
        case .llama: .llamaManager
        }
    }
}
