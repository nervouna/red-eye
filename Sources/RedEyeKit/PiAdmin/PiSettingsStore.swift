import Foundation

public enum PiSettingsScope: Sendable, Equatable, Hashable {
    case global
    case project(workingDirectory: URL)
}

public enum PiSettingsLoadResult: Sendable, Equatable {
    case missing(URL)
    case loaded(URL, [String: JSONValue])
    case requiresExternalEditor(URL, reason: String)
}

public enum PiSettingsWriteResult: Sendable, Equatable {
    case updated(URL, [String: JSONValue])
    case requiresExternalEditor(URL, reason: String)
}

public enum PiSettingsPatchValue<Value: Sendable & Equatable>: Sendable, Equatable {
    case unchanged
    case set(Value)
    case remove
}

public struct PiSettingsPatch: Sendable, Equatable {
    public var defaultProvider: PiSettingsPatchValue<String>
    public var defaultModel: PiSettingsPatchValue<String>
    public var defaultThinkingLevel: PiSettingsPatchValue<String>
    public var enabledModels: PiSettingsPatchValue<[String]>
    public var steeringMode: PiSettingsPatchValue<String>
    public var followUpMode: PiSettingsPatchValue<String>
    public var hideThinkingBlock: PiSettingsPatchValue<Bool>
    public var compaction: PiSettingsPatchValue<[String: JSONValue]>
    public var retry: PiSettingsPatchValue<[String: JSONValue]>
    public var additionalUpdates: [String: PiSettingsPatchValue<JSONValue>]

    public init(
        defaultProvider: PiSettingsPatchValue<String> = .unchanged,
        defaultModel: PiSettingsPatchValue<String> = .unchanged,
        defaultThinkingLevel: PiSettingsPatchValue<String> = .unchanged,
        enabledModels: PiSettingsPatchValue<[String]> = .unchanged,
        steeringMode: PiSettingsPatchValue<String> = .unchanged,
        followUpMode: PiSettingsPatchValue<String> = .unchanged,
        hideThinkingBlock: PiSettingsPatchValue<Bool> = .unchanged,
        compaction: PiSettingsPatchValue<[String: JSONValue]> = .unchanged,
        retry: PiSettingsPatchValue<[String: JSONValue]> = .unchanged,
        additionalUpdates: [String: PiSettingsPatchValue<JSONValue>] = [:]
    ) {
        self.defaultProvider = defaultProvider
        self.defaultModel = defaultModel
        self.defaultThinkingLevel = defaultThinkingLevel
        self.enabledModels = enabledModels
        self.steeringMode = steeringMode
        self.followUpMode = followUpMode
        self.hideThinkingBlock = hideThinkingBlock
        self.compaction = compaction
        self.retry = retry
        self.additionalUpdates = additionalUpdates
    }

    func apply(to object: [String: JSONValue]) -> [String: JSONValue] {
        var result = object
        applyString(defaultProvider, key: "defaultProvider", to: &result)
        applyString(defaultModel, key: "defaultModel", to: &result)
        applyString(defaultThinkingLevel, key: "defaultThinkingLevel", to: &result)
        applyStringArray(enabledModels, key: "enabledModels", to: &result)
        applyString(steeringMode, key: "steeringMode", to: &result)
        applyString(followUpMode, key: "followUpMode", to: &result)
        applyBool(hideThinkingBlock, key: "hideThinkingBlock", to: &result)
        applyObject(compaction, key: "compaction", to: &result)
        applyObject(retry, key: "retry", to: &result)

        for (key, value) in additionalUpdates {
            guard !Self.forbiddenSecretKeys.contains(key) else {
                continue
            }
            switch value {
            case .unchanged:
                break
            case let .set(jsonValue):
                if case let .object(existingObj) = result[key],
                   case let .object(patchObj) = jsonValue {
                    result[key] = .object(Self.deepMerge(existing: existingObj, patch: patchObj))
                } else {
                    result[key] = jsonValue
                }
            case .remove:
                result.removeValue(forKey: key)
            }
        }
        return result
    }

    private func applyString(
        _ value: PiSettingsPatchValue<String>,
        key: String,
        to dict: inout [String: JSONValue]
    ) {
        switch value {
        case .unchanged:
            break
        case let .set(str):
            dict[key] = .string(str)
        case .remove:
            dict.removeValue(forKey: key)
        }
    }

    private func applyStringArray(
        _ value: PiSettingsPatchValue<[String]>,
        key: String,
        to dict: inout [String: JSONValue]
    ) {
        switch value {
        case .unchanged:
            break
        case let .set(items):
            dict[key] = .array(items.map(JSONValue.string))
        case .remove:
            dict.removeValue(forKey: key)
        }
    }

    private func applyBool(
        _ value: PiSettingsPatchValue<Bool>,
        key: String,
        to dict: inout [String: JSONValue]
    ) {
        switch value {
        case .unchanged:
            break
        case let .set(flag):
            dict[key] = .bool(flag)
        case .remove:
            dict.removeValue(forKey: key)
        }
    }

    private func applyObject(
        _ value: PiSettingsPatchValue<[String: JSONValue]>,
        key: String,
        to dict: inout [String: JSONValue]
    ) {
        switch value {
        case .unchanged:
            break
        case let .set(obj):
            if case let .object(existingObj) = dict[key] {
                dict[key] = .object(Self.deepMerge(existing: existingObj, patch: obj))
            } else {
                dict[key] = .object(obj)
            }
        case .remove:
            dict.removeValue(forKey: key)
        }
    }

    private static func deepMerge(
        existing: [String: JSONValue],
        patch: [String: JSONValue]
    ) -> [String: JSONValue] {
        var merged = existing
        for (key, patchValue) in patch {
            if case let .object(existingNested) = merged[key],
               case let .object(patchNested) = patchValue {
                merged[key] = .object(deepMerge(existing: existingNested, patch: patchNested))
            } else {
                merged[key] = patchValue
            }
        }
        return merged
    }

    private static let forbiddenSecretKeys: Set<String> = [
        "apiKey",
        "api_key",
        "bearerToken",
        "bearer_token",
        "credentials"
    ]
}

public struct PiSettingsStore: Sendable {
    static func environmentValue(forKey key: String, override environment: [String: String]?) -> String? {
        if let environment {
            return environment[key]
        }
        guard let raw = getenv(key) else { return nil }
        return String(cString: raw)
    }

    static func blocksImages(in directory: URL?) -> Bool {
        let store = PiSettingsStore()
        if let directory, case let .loaded(_, project) = store.load(scope: .project(workingDirectory: directory)),
           let blocked = project["images"]?["blockImages"]?.boolValue { return blocked }
        if case let .loaded(_, global) = store.load(scope: .global) {
            return global["images"]?["blockImages"]?.boolValue ?? false
        }
        return false
    }

    public init() {}

    public static func settingsURL(
        for scope: PiSettingsScope,
        environment: [String: String]? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        switch scope {
        case .global:
            if let rawDir = environmentValue(forKey: "PI_CODING_AGENT_DIR", override: environment)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !rawDir.isEmpty {
                let expanded = (rawDir as NSString).expandingTildeInPath
                return URL(fileURLWithPath: expanded, isDirectory: true)
                    .appendingPathComponent("settings.json", isDirectory: false)
            }
            return homeDirectory
                .appendingPathComponent(".pi", isDirectory: true)
                .appendingPathComponent("agent", isDirectory: true)
                .appendingPathComponent("settings.json", isDirectory: false)
        case let .project(workingDirectory):
            return workingDirectory
                .appendingPathComponent(".pi", isDirectory: true)
                .appendingPathComponent("settings.json", isDirectory: false)
        }
    }

    public func load(
        scope: PiSettingsScope,
        environment: [String: String]? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> PiSettingsLoadResult {
        let url = Self.settingsURL(for: scope, environment: environment, homeDirectory: homeDirectory)
        return load(fileURL: url)
    }

    public func load(fileURL: URL) -> PiSettingsLoadResult {
        if fileURL.lastPathComponent == "auth.json" {
            return .requiresExternalEditor(fileURL, reason: "Refusing to read auth.json credentials.")
        }

        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return .missing(fileURL)
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            return .requiresExternalEditor(
                fileURL,
                reason: "Unable to read settings file: \(error.localizedDescription)"
            )
        }

        let decoded: JSONValue
        do {
            decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            return .requiresExternalEditor(
                fileURL,
                reason: "Malformed JSON in settings file: \(error.localizedDescription)"
            )
        }

        guard case let .object(object) = decoded else {
            return .requiresExternalEditor(
                fileURL,
                reason: "Settings file root must be a JSON object."
            )
        }

        return .loaded(fileURL, object)
    }

    public func update(
        scope: PiSettingsScope,
        patch: PiSettingsPatch,
        environment: [String: String]? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> PiSettingsWriteResult {
        let url = Self.settingsURL(for: scope, environment: environment, homeDirectory: homeDirectory)
        return try update(fileURL: url, patch: patch)
    }

    public func update(fileURL: URL, patch: PiSettingsPatch) throws -> PiSettingsWriteResult {
        if fileURL.lastPathComponent == "auth.json" {
            return .requiresExternalEditor(fileURL, reason: "Refusing to modify auth.json credentials.")
        }

        let existing: [String: JSONValue]
        switch load(fileURL: fileURL) {
        case .missing:
            existing = [:]
        case let .loaded(_, object):
            existing = object
        case let .requiresExternalEditor(url, reason):
            return .requiresExternalEditor(url, reason: reason)
        }

        let updated = patch.apply(to: existing)
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var encoded = try encoder.encode(JSONValue.object(updated))
        encoded.append(0x0A)
        try encoded.write(to: fileURL, options: .atomic)

        return .updated(fileURL, updated)
    }
}
