import Foundation

struct ModelOption: Identifiable, Equatable, Sendable {
    let provider: String
    let modelID: String
    let name: String?
    var id: String { "\(provider)/\(modelID)" }
    var label: String { name ?? id }

    init(provider: String, modelID: String, name: String? = nil) {
        self.provider = provider
        self.modelID = modelID
        self.name = name
    }

    init?(_ model: JSONValue) {
        guard let provider = model["provider"]?.stringValue, !provider.isEmpty,
              let id = model["id"]?.stringValue, !id.isEmpty else { return nil }
        let name = model["name"]?.stringValue.flatMap { $0.isEmpty || $0 == id ? nil : $0 }
        self.init(provider: provider, modelID: id, name: name)
    }
}

struct OfflineModelCatalog: Equatable, Sendable {
    var defaultModel: ModelOption?
    var defaultThinkingLevel: ThinkingLevel = .medium
    var modelThinkingLevels: [String: ThinkingLevel] = [:]
    var models: [ModelOption] = []

    func thinkingLevel(for model: ModelOption?) -> ThinkingLevel {
        if let model, let level = modelThinkingLevels[model.id] { return level }
        return defaultThinkingLevel
    }

    static func load(
        workspace: URL?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Self {
        let settingsURL = PiSettingsStore.settingsURL(for: .global, environment: environment, homeDirectory: homeDirectory)
        let global = settings(at: settingsURL)
        let project = workspace.map { settings(at: PiSettingsStore.settingsURL(for: .project(workingDirectory: $0))) } ?? [:]
        let effective = global.merging(project) { _, override in override }
        let modelsURL = settingsURL.deletingLastPathComponent().appending(path: "models.json")
        var options = namedModels(at: modelsURL)
        for pattern in effective["enabledModels"]?.arrayValue ?? [] {
            guard let pattern = pattern.stringValue, let option = concreteModel(pattern, knownModels: options) else { continue }
            if options[option.id] == nil { options[option.id] = option }
        }
        let configured: ModelOption?
        if let provider = effective["defaultProvider"]?.stringValue, !provider.isEmpty,
           let modelID = effective["defaultModel"]?.stringValue, !modelID.isEmpty {
            let reference = ModelOption(provider: provider, modelID: modelID)
            configured = options[reference.id] ?? reference
            options[reference.id] = configured
        } else {
            configured = nil
        }
        let level = effective["defaultThinkingLevel"]?.stringValue.flatMap { ThinkingLevel(rawValue: $0) }
        let globalLevels = global["modelThinkingLevels"]?.objectValue ?? [:]
        let projectLevels = project["modelThinkingLevels"]?.objectValue ?? [:]
        let modelLevels = globalLevels.merging(projectLevels) { _, override in override }.compactMapValues {
            $0.stringValue.flatMap { ThinkingLevel(rawValue: $0) }
        }
        return Self(defaultModel: configured, defaultThinkingLevel: level ?? .medium,
                    modelThinkingLevels: modelLevels, models: options.values.sorted { $0.id < $1.id })
    }

    private static func settings(at url: URL) -> [String: JSONValue] {
        if case let .loaded(_, values) = PiSettingsStore().load(fileURL: url) { return values }
        return [:]
    }

    private static func namedModels(at url: URL) -> [String: ModelOption] {
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(JSONValue.self, from: data),
              let providers = config["providers"]?.objectValue else { return [:] }
        var models: [String: ModelOption] = [:]
        for (provider, entry) in providers where !provider.isEmpty {
            for model in entry["models"]?.arrayValue ?? [] {
                guard var fields = model.objectValue else { continue }
                fields["provider"] = .string(provider)
                if let option = ModelOption(.object(fields)) { models[option.id] = option }
            }
        }
        return models
    }

    private static func concreteModel(_ pattern: String, knownModels: [String: ModelOption]) -> ModelOption? {
        let reference = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = knownModels[reference] { return exact }
        guard !reference.contains(where: { "*?[]{}!\\".contains($0) || $0.isWhitespace }) else { return nil }
        let parts = reference.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        var model = parts[1]
        if let suffix = model.lastIndex(of: ":"), suffix != model.startIndex,
           ThinkingLevel(rawValue: String(model[model.index(after: suffix)...])) != nil {
            model = model[..<suffix]
        }
        return ModelOption(provider: String(parts[0]), modelID: String(model))
    }
}
