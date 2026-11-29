import Foundation

public enum LibrarySessionIdentity: Hashable, Equatable, Sendable, Comparable {
    case saved(profileRoot: String, canonicalFilePath: String)
    case draft(SessionHandle)

    public var profileRoot: String? {
        if case let .saved(profileRoot, _) = self {
            return profileRoot
        }
        return nil
    }

    public var canonicalFilePath: String? {
        if case let .saved(_, canonicalFilePath) = self {
            return canonicalFilePath
        }
        return nil
    }

    public var draftHandle: SessionHandle? {
        if case let .draft(handle) = self {
            return handle
        }
        return nil
    }

    public var stableSortKey: String {
        switch self {
        case let .saved(profileRoot, canonicalFilePath):
            return "saved:\(profileRoot):\(canonicalFilePath)"
        case let .draft(handle):
            return "draft:\(handle.id.uuidString)"
        }
    }

    public static func < (lhs: LibrarySessionIdentity, rhs: LibrarySessionIdentity) -> Bool {
        lhs.stableSortKey < rhs.stableSortKey
    }

    public static func canonicalPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

public enum LibraryConversationStatus: String, Codable, Equatable, Hashable, Sendable, CaseIterable, Comparable {
    case needsInput
    case interrupted
    case working
    case ready
    case draft
    case saved

    public var displayName: String {
        switch self {
        case .needsInput:
            return "Needs Input"
        case .interrupted:
            return "Interrupted"
        case .working:
            return "Working"
        case .ready:
            return "Ready"
        case .draft:
            return "Draft"
        case .saved:
            return "Saved"
        }
    }

    public var precedence: Int {
        switch self {
        case .needsInput:
            return 0
        case .interrupted:
            return 1
        case .working:
            return 2
        case .ready:
            return 3
        case .draft:
            return 4
        case .saved:
            return 5
        }
    }

    public static func < (lhs: LibraryConversationStatus, rhs: LibraryConversationStatus) -> Bool {
        lhs.precedence < rhs.precedence
    }
}

public struct LibraryConversationRow: Identifiable, Equatable, Sendable {
    public var id: LibrarySessionIdentity { identity }
    public let identity: LibrarySessionIdentity
    public let sessionId: String?
    public let sessionFile: URL?
    public let workingDirectory: URL?
    public let title: String
    public let hasExplicitName: Bool
    public let isEphemeral: Bool
    public let isMissingFile: Bool
    public let isPinned: Bool
    public let status: LibraryConversationStatus
    public let lastUpdated: Date
    public let createdAt: Date
    public let hasActiveWorker: Bool
    public let hasUnreadableMetadata: Bool
    public let hasMissingWorkspace: Bool

    public init(
        identity: LibrarySessionIdentity,
        sessionId: String? = nil,
        sessionFile: URL? = nil,
        workingDirectory: URL? = nil,
        title: String,
        hasExplicitName: Bool = false,
        isEphemeral: Bool = false,
        isMissingFile: Bool = false,
        isPinned: Bool = false,
        status: LibraryConversationStatus,
        lastUpdated: Date,
        createdAt: Date? = nil,
        hasActiveWorker: Bool = false,
        hasUnreadableMetadata: Bool = false,
        hasMissingWorkspace: Bool = false
    ) {
        self.identity = identity
        self.sessionId = sessionId
        self.sessionFile = sessionFile
        self.workingDirectory = workingDirectory
        self.title = title
        self.hasExplicitName = hasExplicitName
        self.isEphemeral = isEphemeral
        self.isMissingFile = isMissingFile
        self.isPinned = isPinned
        self.status = status
        self.lastUpdated = lastUpdated
        self.createdAt = createdAt ?? lastUpdated
        self.hasActiveWorker = hasActiveWorker
        self.hasUnreadableMetadata = hasUnreadableMetadata
        self.hasMissingWorkspace = hasMissingWorkspace
    }

    public static func resolvedTitle(
        explicitName: String?,
        firstUserLine: String?,
        sessionId: String?,
        isDraft: Bool
    ) -> (title: String, hasExplicitName: Bool) {
        if let explicitName {
            let trimmed = explicitName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return (trimmed, true)
            }
        }
        if let firstUserLine {
            let firstLine = firstUserLine
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            if let firstLine, !firstLine.isEmpty {
                return (firstLine, false)
            }
        }
        if let sessionId {
            let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return (String(trimmed.prefix(8)), false)
            }
        }
        if isDraft {
            return ("New Conversation", false)
        }
        return ("Untitled Conversation", false)
    }

    public static func disambiguatedWorkspaceLabels(for directories: [URL]) -> [String: String] {
        var uniquePaths: [String: [String]] = [:]
        for directory in directories {
            let canonical = LibrarySessionIdentity.canonicalPath(for: directory)
            if uniquePaths[canonical] == nil {
                let components = URL(fileURLWithPath: canonical).pathComponents.filter { $0 != "/" }
                uniquePaths[canonical] = components.isEmpty ? ["/"] : components
            }
        }

        var depthByPath: [String: Int] = Dictionary(
            uniqueKeysWithValues: uniquePaths.keys.map { ($0, 1) }
        )

        while true {
            var groups: [String: [String]] = [:]
            for (path, components) in uniquePaths {
                let depth = depthByPath[path] ?? 1
                let count = min(depth, components.count)
                let label = components.suffix(count).joined(separator: "/")
                groups[label, default: []].append(path)
            }

            var grew = false
            for (_, paths) in groups where paths.count > 1 {
                for path in paths {
                    let currentDepth = depthByPath[path] ?? 1
                    let maxDepth = uniquePaths[path]?.count ?? 1
                    if currentDepth < maxDepth {
                        depthByPath[path] = currentDepth + 1
                        grew = true
                    }
                }
            }
            if !grew {
                break
            }
        }

        var result: [String: String] = [:]
        for (path, components) in uniquePaths {
            let depth = depthByPath[path] ?? 1
            let count = min(depth, components.count)
            result[path] = components.suffix(count).joined(separator: "/")
        }
        return result
    }
}
