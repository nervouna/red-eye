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
    @ObservationIgnored private var pendingInitialPreferences: AppPreferences?
    @ObservationIgnored weak var keyWindow: WindowState?
    var settingsTab = SettingsTab.general
    var historyRoots: [String]
    var autoRetryByGeneration: [WorkerGeneration: Bool] = [:]

    init(preferencesStore: PreferencesStore = PreferencesStore()) {
        let preferences = preferencesStore.load()
        pendingInitialPreferences = preferences
        historyRoots = preferences.extraSessionRoots
        let configuration = LaunchConfiguration(executablePath: preferences.customPiExecutablePath)
        launch = configuration
        registry = SessionRegistry { directory, mode in
            try await configuration.makeWorker(directory: directory, mode: mode)
        }
    }

    public func consumeInitialPreferences() -> AppPreferences? {
        defer { pendingInitialPreferences = nil }
        return pendingInitialPreferences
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

    func autoRetryEnabled(for generation: WorkerGeneration) -> Bool? {
        autoRetryByGeneration[generation]
    }

    func recordAutoRetry(_ enabled: Bool, for generation: WorkerGeneration) {
        if autoRetryByGeneration.count > 32, let oldest = autoRetryByGeneration.keys.min() {
            autoRetryByGeneration[oldest] = nil
        }
        autoRetryByGeneration[generation] = enabled
    }
}

@MainActor
@Observable
private final class LaunchConfiguration {
    var executablePath: String?
    var trust = LaunchTrust.default
    private var storedOffline: Bool?
    var offline: Bool {
        get { storedOffline ?? UserDefaults.standard.bool(forKey: "offlineLaunch") }
        set {
            storedOffline = newValue
            UserDefaults.standard.set(newValue, forKey: "offlineLaunch")
        }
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
    case approve = "Approve for Next Session"
    case noApprove = "Decline for Next Session"

    var id: Self { self }
    var override: PiWorkerLaunchOptions.TrustOverride {
        switch self {
        case .default: .default
        case .approve: .approve
        case .noApprove: .noApprove
        }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, defaults, shortcuts, trust

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .defaults: "Models & Behavior"
        case .shortcuts: "Shortcuts"
        case .trust: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gear"
        case .defaults: "slider.horizontal.3"
        case .shortcuts: "keyboard"
        case .trust: "wrench.and.screwdriver"
        }
    }
}

enum QueueDeliveryOption {
    static let values = ["one-at-a-time", "all"]

    static func displayLabel(for rawValue: String) -> String {
        switch rawValue {
        case "one-at-a-time": "One message at a time"
        case "all": "All queued messages at once"
        default: rawValue
        }
    }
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
            general
                .tabItem { Label(SettingsTab.general.title, systemImage: SettingsTab.general.symbol) }
                .tag(SettingsTab.general)
            PiDefaultsView(session: application.keyWindow?.session)
                .tabItem { Label(SettingsTab.defaults.title, systemImage: SettingsTab.defaults.symbol) }
                .tag(SettingsTab.defaults)
            KeyboardShortcutsView()
                .tabItem { Label(SettingsTab.shortcuts.title, systemImage: SettingsTab.shortcuts.symbol) }
                .tag(SettingsTab.shortcuts)
            administration
                .tabItem { Label(SettingsTab.trust.title, systemImage: SettingsTab.trust.symbol) }
                .tag(SettingsTab.trust)
        }
        .frame(width: 680, height: 500)
        .modifier(RedEyeAppearanceModifier())
        .sheet(isPresented: $authPresented) {
            AuthStatusView(
                application: application,
                directory: administrationDirectory,
                provider: application.keyWindow?.session.selectedModel?["provider"]?.stringValue
            )
        }
        .sheet(item: $handoff) { item in TerminalHandoffView(handoff: item.handoff) }
        .alert(
            packageAction == "install" ? "Install Package" : "Remove Package",
            isPresented: Binding(get: { packageAction != nil }, set: { if !$0 { packageAction = nil } })
        ) {
            TextField("Package name or URL", text: $packageSource)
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
                .pickerStyle(.segmented)
            }

            Section {
                if application.historyRoots.isEmpty {
                    Text("No additional history folders configured.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(application.historyRoots, id: \.self) { path in
                        HStack {
                            Text(verbatim: NSString(string: path).abbreviatingWithTildeInPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(path)
                            Spacer()
                            Button("Remove") { setRoots(application.historyRoots.filter { $0 != path }) }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Button("Add History Folder…") {
                    guard let url = chooseDirectory(title: "Add History Folder") else { return }
                    let path = LibrarySessionIdentity.canonicalPath(for: url)
                    if !application.historyRoots.contains(path) { setRoots(application.historyRoots + [path]) }
                }
            } header: {
                Text("History Folders")
            } footer: {
                SettingsSectionFooter(text: "Additional folders Red Eye scans for saved Pi conversations.")
            }
        }
        .formStyle(.grouped)
    }

    private var administration: some View {
        Form {
            Section("Pi CLI Executable") {
                LabeledContent("Location") {
                    Text(application.executablePath.map { NSString(string: $0).abbreviatingWithTildeInPath } ?? "Find Pi on PATH")
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                HStack(spacing: 8) {
                    Button("Choose Executable…") { chooseExecutable() }
                    Button("Use PATH") { setExecutable(nil) }
                        .disabled(application.executablePath == nil)
                    Button("Check Version") { Task { await checkVersion() } }
                        .disabled(checkingVersion)
                }
                if let versionStatus {
                    Text(versionStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Account & Sign-In") {
                Button("Check Account & Sign-In Status…") { authPresented = true }
                Button("Sign In to Provider in Terminal…") { present(.login) }
                Button("Sign Out of Provider in Terminal…") { present(.logout) }
            }

            Section {
                Picker("Extension Trust Policy", selection: $application.trust) {
                    ForEach(LaunchTrust.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Start Offline", isOn: $application.offline)
            } header: {
                Text("Project Extension Trust & Startup")
            } footer: {
                SettingsSectionFooter(text: "Pi asks before loading workspace extensions and skills. Offline mode skips Pi's startup network requests without sandboxing tools or model providers.")
            }

            Section("Terminal Administration") {
                Button("Manage MCP Servers in Terminal…") { present(.mcpManager) }
                Button("Manage Local Models in Terminal…") { present(.llamaManager) }
                Button("Manage Project Trust in Terminal…") { present(.trust) }
                Button("Import Conversation in Terminal…") { present(.importSession) }
                Button("Share Conversation in Terminal…") { present(.share) }
                Button("Reload Session in Terminal…") { present(.reload) }
                Button("Install Package in Terminal…") { packageAction = "install"; packageSource = "" }
                Button("Remove Package in Terminal…") { packageAction = "remove"; packageSource = "" }
                Button("Update Pi & Packages in Terminal…") { present(.update) }
                Button("Report a Bug in Terminal…") { present(.bug) }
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
            let plan = PiCLIHandoffService().buildTerminalHandoff(
                operation: operation,
                workingDirectory: administrationDirectory,
                sessionFile: nil,
                executablePath: application.executablePath ?? "pi"
            )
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

private struct SettingsSectionFooter: View {
    let text: LocalizedStringKey

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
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
            Section {
                Picker("Scope", selection: $project) {
                    Text("Global").tag(false)
                    if directory != nil { Text("Project").tag(true) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Settings File") {
                    Text(NSString(string: PiSettingsStore.settingsURL(for: scope).path).abbreviatingWithTildeInPath)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            } footer: {
                SettingsSectionFooter(text: "Defaults apply when starting a new Pi session and do not affect active conversations.")
            }

            Section("Models & Thinking") {
                TextField("Default Provider", text: $provider, prompt: Text("Inherit"))
                TextField("Default Model", text: $model, prompt: Text("Inherit"))
                Picker("Default Thinking", selection: $thinking) {
                    Text("Inherit").tag("")
                    ForEach(["off", "minimal", "low", "medium", "high", "xhigh", "max"], id: \.self) { level in
                        Text(thinkingLabel(for: level)).tag(level)
                    }
                    if !thinking.isEmpty, !["off", "minimal", "low", "medium", "high", "xhigh", "max"].contains(thinking) {
                        Text(thinking).tag(thinking)
                    }
                }
                TextField("Enabled Models", text: $enabledModels, prompt: Text("One pattern per line, in cycle order"), axis: .vertical)
                    .lineLimit(3...5)
                Button("Choose from Model Catalog…") { catalogPresented = true }
                    .disabled(session?.controls.workerPhase != .ready)
            }
            .disabled(!editable)

            Section("Queue & Automation") {
                deliveryPicker("Send Next Turn Delivery", value: $steering)
                deliveryPicker("Send After Turn Delivery", value: $followUp)
                choice("Auto-Summarize Context", value: $compaction, choices: ["Enabled", "Disabled"])
                choice("Auto-Retry on Error", value: $retry, choices: ["Enabled", "Disabled"])
            }
            .disabled(!editable)

            Section {
                HStack(spacing: 8) {
                    Button("Save Defaults") { save() }
                        .buttonStyle(.borderedProminent)
                        .tint(RedEyeBrand.accent)
                        .disabled(!editable)
                    Button("Reload") { load() }
                    Spacer()
                    Button("Open Raw settings.json…") {
                        let file = PiSettingsStore.settingsURL(for: scope)
                        guard FileManager.default.fileExists(atPath: file.path) else {
                            status = "No settings file yet. Save a setting to create it."
                            return
                        }
                        if !NSWorkspace.shared.open(file) { status = "No editor could open settings.json." }
                    }
                }
                if !status.isEmpty {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: scope) { load() }
        .sheet(isPresented: $catalogPresented) {
            if let session { ScopedModelsPicker(session: session, patterns: $enabledModels) }
        }
    }

    private func thinkingLabel(for value: String) -> String {
        switch value {
        case "off": "Off"
        case "minimal": "Minimal"
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "Extra High"
        case "max": "Max"
        default: value
        }
    }

    private func deliveryPicker(_ label: String, value: Binding<String>) -> some View {
        Picker(label, selection: value) {
            Text("Inherit").tag("")
            ForEach(QueueDeliveryOption.values, id: \.self) { option in
                Text(QueueDeliveryOption.displayLabel(for: option)).tag(option)
            }
            if !value.wrappedValue.isEmpty, !QueueDeliveryOption.values.contains(value.wrappedValue) {
                Text(value.wrappedValue).tag(value.wrappedValue)
            }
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
            status = "No settings file in this scope yet."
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
            defaultProvider: stringPatch(provider, key: "defaultProvider"),
            defaultModel: stringPatch(model, key: "defaultModel"),
            defaultThinkingLevel: stringPatch(thinking, key: "defaultThinkingLevel"),
            steeringMode: stringPatch(steering, key: "steeringMode"),
            followUpMode: stringPatch(followUp, key: "followUpMode")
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
                status = "Saved. Changes apply to new Pi sessions."
            case .requiresExternalEditor:
                status = "Could not safely edit this file. Open it in an external editor."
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
        RedEyeSheetScaffold(
            symbol: "checklist",
            title: "Model Catalog",
            subtitle: "Choose exact model IDs for cycling. Reorder them or add patterns in the Enabled Models field before saving."
        ) {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Filter models…", text: $query)
                    .textFieldStyle(.roundedBorder)
                RedEyeSheetInsetBox {
                    if models.isEmpty {
                        Text(status)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(20)
                    } else {
                        List(filtered) { model in
                            Button {
                                if selection.contains(model.id) { selected.removeAll { $0 == model.id } }
                                else { selected.append(model.id) }
                            } label: {
                                HStack {
                                    Text(model.label)
                                    Spacer()
                                    if selection.contains(model.id) {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(RedEyeBrand.accent)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selection.contains(model.id) ? .isSelected : [])
                        }
                        .scrollContentBackground(.hidden)
                    }
                }
            }
        } footer: {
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
                .keyboardShortcut(.cancelAction)
            Button("Use Selection") {
                patterns = selected.joined(separator: "\n")
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .tint(RedEyeBrand.accent)
            .keyboardShortcut(.defaultAction)
        }
        .frame(width: 590, height: 440)
        .task {
            selected = patterns.split(whereSeparator: \.isNewline).map(String.init)
            do {
                let loaded = try await session.loadAvailableModels().compactMap(ModelOption.init)
                guard !Task.isCancelled else { return }
                models = loaded
                status = "No models available in this session."
            } catch {
                if !Task.isCancelled { status = "Could not load models from the active session." }
            }
        }
    }

    private func add(_ models: [ModelOption]) {
        var keys = Set(selected)
        for model in models where keys.insert(model.id).inserted { selected.append(model.id) }
    }
}

enum KeyboardShortcutsCatalog {
    struct ShortcutItem: Identifiable, Equatable {
        let id: String
        let title: String
        let subtitle: String?
        let chords: [MacShortcutChord]
        let statusLabel: String?
    }

    struct SectionGroup: Identifiable, Equatable {
        let id: String
        let title: String
        let isAppSection: Bool
        let items: [ShortcutItem]
    }

    private static let appItems: [ShortcutItem] = [
        ShortcutItem(id: "redeye.newConversation", title: "New Conversation", subtitle: "File", chords: [MacShortcutChord(key: "n", modifiers: [.command])], statusLabel: nil),
        ShortcutItem(id: "redeye.newWindow", title: "New Window", subtitle: "File", chords: [MacShortcutChord(key: "n", modifiers: [.shift, .command])], statusLabel: nil),
        ShortcutItem(id: "redeye.openConversation", title: "Open Conversation…", subtitle: "File", chords: [MacShortcutChord(key: "o", modifiers: [.command])], statusLabel: nil),
        ShortcutItem(id: "redeye.findInConversation", title: "Find in Conversation", subtitle: "Edit", chords: [MacShortcutChord(key: "f", modifiers: [.command])], statusLabel: nil),
        ShortcutItem(id: "redeye.findNext", title: "Find Next", subtitle: "Edit", chords: [MacShortcutChord(key: "g", modifiers: [.command])], statusLabel: nil),
        ShortcutItem(id: "redeye.findPrevious", title: "Find Previous", subtitle: "Edit", chords: [MacShortcutChord(key: "g", modifiers: [.shift, .command])], statusLabel: nil),
        ShortcutItem(id: "redeye.searchConversations", title: "Search Conversations", subtitle: "Edit", chords: [MacShortcutChord(key: "f", modifiers: [.shift, .command])], statusLabel: nil),
        ShortcutItem(id: "redeye.toggleSidebar", title: "Show/Hide Sidebar", subtitle: "View", chords: [MacShortcutChord(key: "s", modifiers: [.control, .command])], statusLabel: nil),
        ShortcutItem(id: "redeye.toggleInspector", title: "Show/Hide Inspector", subtitle: "View", chords: [MacShortcutChord(key: "0", modifiers: [.option, .command])], statusLabel: nil),
        ShortcutItem(id: "redeye.settings", title: "Settings…", subtitle: "Red Eye", chords: [MacShortcutChord(key: ",", modifiers: [.command])], statusLabel: nil),
        ShortcutItem(id: "redeye.closeWindow", title: "Close Window", subtitle: "File", chords: [MacShortcutChord(key: "w", modifiers: [.command])], statusLabel: nil),
        ShortcutItem(id: "redeye.quit", title: "Quit Red Eye", subtitle: "Red Eye", chords: [MacShortcutChord(key: "q", modifiers: [.command])], statusLabel: nil)
    ]

    static func groupedSections(query: String, report: KeybindingsImportReport?) -> [SectionGroup] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var groups: [SectionGroup] = []

        let filteredApp = appItems.filter { item in
            trimmed.isEmpty
                || item.title.localizedStandardContains(trimmed)
                || (item.subtitle?.localizedStandardContains(trimmed) == true)
                || item.chords.contains { $0.displayString.localizedStandardContains(trimmed) }
        }
        if !filteredApp.isEmpty {
            groups.append(SectionGroup(id: "redeye.app", title: "Red Eye", isAppSection: true, items: filteredApp))
        }

        var categoryOrder: [String] = []
        var itemsByCategory: [String: [ShortcutItem]] = [:]

        for action in PiKeybindingsImporter.defaultCatalog {
            let item = piShortcutItem(for: action, report: report)
            let matches = trimmed.isEmpty
                || item.title.localizedStandardContains(trimmed)
                || action.id.localizedStandardContains(trimmed)
                || categoryTitle(for: action.category).localizedStandardContains(trimmed)
                || item.chords.contains { $0.displayString.localizedStandardContains(trimmed) }
            guard matches else { continue }

            if itemsByCategory[action.category] == nil {
                categoryOrder.append(action.category)
                itemsByCategory[action.category] = []
            }
            itemsByCategory[action.category]?.append(item)
        }

        for category in categoryOrder {
            if let items = itemsByCategory[category], !items.isEmpty {
                groups.append(SectionGroup(
                    id: category,
                    title: categoryTitle(for: category),
                    isAppSection: false,
                    items: items
                ))
            }
        }

        return groups
    }

    private static func piShortcutItem(for action: KeybindingActionDescriptor, report: KeybindingsImportReport?) -> ShortcutItem {
        let title = readableTitle(for: action.id)
        if let binding = report?.bindings.first(where: { $0.actionId == action.id }) {
            if binding.status == .disabled {
                return ShortcutItem(id: action.id, title: title, subtitle: action.id, chords: [], statusLabel: "Disabled in Pi")
            }
            let chords = binding.effectiveMacShortcuts
            if chords.isEmpty, binding.rawBindings != nil {
                return ShortcutItem(id: action.id, title: title, subtitle: action.id, chords: [], statusLabel: "Terminal only")
            }
            if !chords.isEmpty {
                return ShortcutItem(id: action.id, title: title, subtitle: action.id, chords: chords, statusLabel: nil)
            }
        }
        let defaults = action.defaultMacShortcuts
        return ShortcutItem(
            id: action.id,
            title: title,
            subtitle: action.id,
            chords: defaults,
            statusLabel: defaults.isEmpty ? "No Mac shortcut" : nil
        )
    }

    private static func categoryTitle(for category: String) -> String {
        switch category {
        case "tui.editor": "Editor Navigation & Editing"
        case "tui.input": "Composer Input"
        case "tui.select": "Selection Popovers"
        case "tui.altScreen": "Transcript & Search"
        case "app": "Application"
        case "app.editor": "External Editor"
        case "app.clipboard": "Clipboard"
        case "app.session": "Conversations & Sessions"
        case "app.model": "Model Switching"
        case "app.models": "Model Catalog"
        case "app.thinking": "Thinking Level"
        case "app.tools": "Tool Steps"
        case "app.message": "Messages & Queue"
        case "app.tree": "Branch Navigation"
        case "app.tree.filter": "Branch Filters"
        default: category
        }
    }

    private static func readableTitle(for actionID: String) -> String {
        let leaf = actionID.split(separator: ".").last.map(String.init) ?? actionID
        var words: [String] = []
        var current = ""
        for ch in leaf {
            if ch.isUppercase && !current.isEmpty {
                words.append(current)
                current = String(ch)
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.map(\.localizedCapitalized).joined(separator: " ")
    }
}

public struct KeyboardShortcutsView: View {
    @State private var report: KeybindingsImportReport?
    @State private var query = ""
    @State private var error: String?
    @State private var showConflicts = false

    public init() {}

    public var body: some View {
        let sections = KeyboardShortcutsCatalog.groupedSections(query: query, report: report)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search shortcuts…", text: $query)
                        .textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RedEyeBrand.cardSurface, in: RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: RedEyeMetrics.controlRadius)
                        .strokeBorder(RedEyeBrand.subtleBorder, lineWidth: 1)
                }

                Button("Read keybindings.json") { importBindings() }
                Button("Conflicts (\(report?.conflicts.count ?? 0))") { showConflicts = true }
                    .disabled(report == nil)
            }

            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(RedEyeBrand.needsInput)
            } else {
                Text("Red Eye uses native macOS shortcuts. Pi Terminal bindings from keybindings.json are shown for reference.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            RedEyeSheetInsetBox {
                if sections.isEmpty {
                    Text("No matching shortcuts")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(20)
                } else {
                    List {
                        ForEach(sections) { section in
                            Section(section.title) {
                                ForEach(section.items) { item in
                                    shortcutRow(item)
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 580, minHeight: 380)
        .sheet(isPresented: $showConflicts) {
            ShortcutConflictsSheet(report: report)
        }
    }

    private func shortcutRow(_ item: KeyboardShortcutsCatalog.ShortcutItem) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.callout)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let statusLabel = item.statusLabel {
                Text(statusLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 6) {
                    ForEach(Array(item.chords.enumerated()), id: \.offset) { _, chord in
                        RedEyeKeycapBadge(text: chord.displayString)
                    }
                }
            }
        }
        .padding(.vertical, 2)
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

private struct ShortcutConflictsSheet: View {
    let report: KeybindingsImportReport?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        RedEyeSheetScaffold(
            symbol: "exclamationmark.triangle",
            symbolColor: RedEyeBrand.needsInput,
            title: "Shortcut Conflicts",
            subtitle: "Overlapping bindings detected in Pi's keybindings.json."
        ) {
            VStack(alignment: .leading, spacing: 10) {
                if let report {
                    RedEyeSheetInsetBox {
                        if report.conflicts.isEmpty {
                            Text("No conflicts found in the imported Pi shortcuts.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .padding(20)
                        } else {
                            List(report.conflicts, id: \.chord) { conflict in
                                HStack(spacing: 10) {
                                    RedEyeKeycapBadge(text: conflict.chord.displayString)
                                    Text(conflict.actionIds.joined(separator: ", "))
                                        .font(.callout)
                                }
                            }
                            .scrollContentBackground(.hidden)
                        }
                    }
                    if !report.unknownActionIds.isEmpty {
                        Text("Unrecognized actions in keybindings.json: \(report.unknownActionIds.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } footer: {
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .tint(RedEyeBrand.accent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 480, height: 340)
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
        RedEyeSheetScaffold(
            symbol: "person.crop.circle.badge.checkmark",
            title: "Account & Sign-In Status",
            subtitle: "Check provider readiness without reading, printing, or refreshing credentials."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Provider (for example anthropic or openai)", text: Binding(get: { provider ?? "" }, set: { provider = $0 }))
                    .textFieldStyle(.roundedBorder)
                if let status {
                    RedEyeSheetInsetBox {
                        Text(status)
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                }
            }
        } footer: {
            Button("Check Status") { request = (request ?? 0) + 1 }
                .disabled(provider?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .tint(RedEyeBrand.accent)
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 440)
        .task(id: request) {
            guard request != nil else { return }
            let provider = self.provider
            status = "Checking…"
            do {
                let executable = try await application.resolvePi()
                let readiness = try await PiAuthStatus.check(
                    executable: executable.executableURL,
                    directory: directory,
                    provider: provider,
                    model: nil
                )
                guard !Task.isCancelled else { return }
                switch readiness {
                case .ready: status = "Ready"
                case .notReady: status = "Not ready. Sign in or check your credential configuration in Pi."
                case .invalid: status = "Invalid provider or configuration."
                }
            } catch {
                if !Task.isCancelled { status = "Could not check Pi account status." }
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
