import Foundation

public enum ConversationGroupingMode: String, Codable, Equatable, Sendable, CaseIterable, Identifiable {
    case day
    case workingDirectory
    case status

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .day:
            return "Day"
        case .workingDirectory:
            return "Working Directory"
        case .status:
            return "Status"
        }
    }
}

public struct AppPreferences: Codable, Equatable, Sendable {
    public static let defaultConversationsWidth: Double = 250
    public static let conversationsWidthRange: ClosedRange<Double> = 200...360
    public static let defaultSessionInfoWidth: Double = 290
    public static let sessionInfoWidthRange: ClosedRange<Double> = 240...400

    public var showConversations: Bool
    public var conversationsWidth: Double
    public var showSessionInfo: Bool
    public var sessionInfoWidth: Double
    public var groupingMode: ConversationGroupingMode
    public var pinnedReferences: [String]
    public var recentReferences: [String]
    public var extraSessionRoots: [String]
    public var customPiExecutablePath: String?

    public init(
        showConversations: Bool = true,
        conversationsWidth: Double = AppPreferences.defaultConversationsWidth,
        showSessionInfo: Bool = false,
        sessionInfoWidth: Double = AppPreferences.defaultSessionInfoWidth,
        groupingMode: ConversationGroupingMode = .day,
        pinnedReferences: [String] = [],
        recentReferences: [String] = [],
        extraSessionRoots: [String] = [],
        customPiExecutablePath: String? = nil
    ) {
        self.showConversations = showConversations
        self.conversationsWidth = Self.clamp(conversationsWidth, to: Self.conversationsWidthRange)
        self.showSessionInfo = showSessionInfo
        self.sessionInfoWidth = Self.clamp(sessionInfoWidth, to: Self.sessionInfoWidthRange)
        self.groupingMode = groupingMode
        self.pinnedReferences = pinnedReferences
        self.recentReferences = recentReferences
        self.extraSessionRoots = extraSessionRoots
        self.customPiExecutablePath = customPiExecutablePath
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let showConversations = try container.decodeIfPresent(Bool.self, forKey: .showConversations) ?? true
        let rawConversationsWidth = try container.decodeIfPresent(Double.self, forKey: .conversationsWidth)
            ?? Self.defaultConversationsWidth
        let showSessionInfo = try container.decodeIfPresent(Bool.self, forKey: .showSessionInfo) ?? false
        let rawSessionInfoWidth = try container.decodeIfPresent(Double.self, forKey: .sessionInfoWidth)
            ?? Self.defaultSessionInfoWidth
        let groupingMode = try container.decodeIfPresent(ConversationGroupingMode.self, forKey: .groupingMode)
            ?? .day
        let pinnedReferences = try container.decodeIfPresent([String].self, forKey: .pinnedReferences) ?? []
        let recentReferences = try container.decodeIfPresent([String].self, forKey: .recentReferences) ?? []
        let extraSessionRoots = try container.decodeIfPresent([String].self, forKey: .extraSessionRoots) ?? []
        let customPiExecutablePath = try container.decodeIfPresent(String.self, forKey: .customPiExecutablePath)

        self.init(
            showConversations: showConversations,
            conversationsWidth: rawConversationsWidth,
            showSessionInfo: showSessionInfo,
            sessionInfoWidth: rawSessionInfoWidth,
            groupingMode: groupingMode,
            pinnedReferences: pinnedReferences,
            recentReferences: recentReferences,
            extraSessionRoots: extraSessionRoots,
            customPiExecutablePath: customPiExecutablePath
        )
    }

    public func clamped() -> AppPreferences {
        AppPreferences(
            showConversations: showConversations,
            conversationsWidth: conversationsWidth,
            showSessionInfo: showSessionInfo,
            sessionInfoWidth: sessionInfoWidth,
            groupingMode: groupingMode,
            pinnedReferences: pinnedReferences,
            recentReferences: recentReferences,
            extraSessionRoots: extraSessionRoots,
            customPiExecutablePath: customPiExecutablePath
        )
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

public struct PreferencesStore: Sendable {
    public let fileURL: URL

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("RedEye", isDirectory: true)
            .appendingPathComponent("preferences.json", isDirectory: false)
    }

    public init(fileURL: URL = PreferencesStore.defaultURL) {
        self.fileURL = fileURL
    }

    public func load() -> AppPreferences {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return AppPreferences()
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try JSONDecoder().decode(AppPreferences.self, from: data)
            return decoded.clamped()
        } catch {
            return AppPreferences()
        }
    }

    public func save(_ preferences: AppPreferences) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(preferences.clamped())
        try data.write(to: fileURL, options: [.atomic])
    }
}
