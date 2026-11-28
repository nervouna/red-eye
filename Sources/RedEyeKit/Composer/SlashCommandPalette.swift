import Foundation

public enum SlashCommandOrigin: String, Equatable, Hashable, Sendable {
    case native
    case handoff
    case `extension`
    case skill
    case template

    public var displayLabel: String {
        switch self {
        case .native:
            return "Native"
        case .handoff:
            return "Terminal Handoff"
        case .extension:
            return "Extension"
        case .skill:
            return "Skill"
        case .template:
            return "Template"
        }
    }
}

public enum NativeSlashAction: String, CaseIterable, Equatable, Hashable, Sendable {
    case new
    case resume
    case name
    case session
    case model
    case thinking
    case scopedModels = "scoped-models"
    case settings
    case fork
    case clone
    case compact
    case copy
    case export
    case tree
    case hotkeys
    case changelog
    case debug
    case quit

    public var defaultDescription: String {
        switch self {
        case .new: "Start a new conversation"
        case .resume: "Resume a saved conversation"
        case .name: "Rename the current conversation"
        case .session: "Show session info and usage"
        case .model: "Choose or switch the active model"
        case .thinking: "Set the thinking level"
        case .scopedModels: "Manage scoped models"
        case .settings: "Open Red Eye and Pi settings"
        case .fork: "Fork from a user message"
        case .clone: "Clone the current branch"
        case .compact: "Compact conversation context"
        case .copy: "Copy the last assistant reply"
        case .export: "Export conversation"
        case .tree: "Browse the session tree"
        case .hotkeys: "Show keyboard shortcuts"
        case .changelog: "Show Pi release notes"
        case .debug: "Show redacted diagnostics"
        case .quit: "Quit Red Eye"
        }
    }
}

public enum TerminalHandoffAction: String, CaseIterable, Equatable, Hashable, Sendable {
    case login
    case logout
    case `import`
    case share
    case bug
    case trust
    case reload
    case mcp
    case llama

    public var defaultDescription: String {
        switch self {
        case .login: "Sign in to a provider in Pi Terminal"
        case .logout: "Sign out of a provider in Pi Terminal"
        case .import: "Import a session in Pi Terminal"
        case .share: "Share this session in Pi Terminal"
        case .bug: "Create a Pi bug report in Terminal"
        case .trust: "Manage saved project trust in Pi Terminal"
        case .reload: "Reload Pi resources in Terminal"
        case .mcp: "Manage MCP servers in Pi Terminal"
        case .llama: "Manage llama.cpp models in Pi Terminal"
        }
    }
}

public enum SlashSubmissionResolution: Equatable, Hashable, Sendable {
    case nativeAction(NativeSlashAction, arguments: String?)
    case terminalHandoff(TerminalHandoffAction, arguments: String?)
    case sendPromptToPi(commandName: String, rawInput: String)
    case unsupportedTUIOnly(commandName: String)
    case notASlashCommand
}

public struct SlashCommandEntry: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let description: String?
    public let origin: SlashCommandOrigin
    public let hasNameCollision: Bool
    public let originDetail: String?
    public let sourceInfo: SourceInfo?
    public let nativeAction: NativeSlashAction?
    public let handoffAction: TerminalHandoffAction?

    public var slashName: String { "/\(name)" }

    public var originBadgeText: String {
        if let originDetail, !originDetail.isEmpty {
            return "\(origin.displayLabel) (\(originDetail))"
        }
        return origin.displayLabel
    }

    public init(
        id: String,
        name: String,
        description: String?,
        origin: SlashCommandOrigin,
        hasNameCollision: Bool,
        originDetail: String?,
        sourceInfo: SourceInfo?,
        nativeAction: NativeSlashAction?,
        handoffAction: TerminalHandoffAction?
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.origin = origin
        self.hasNameCollision = hasNameCollision
        self.originDetail = originDetail
        self.sourceInfo = sourceInfo
        self.nativeAction = nativeAction
        self.handoffAction = handoffAction
    }
}

public struct SlashCommandPalette: Equatable, Sendable {
    public static let nativeCommands: [NativeSlashAction] = NativeSlashAction.allCases
    public static let handoffCommands: [TerminalHandoffAction] = TerminalHandoffAction.allCases
    public static let excludedTUIOnlyCommands: Set<String> = ["arminsayshi", "dementedelves"]
    public static var totalKnownPiCommandsCount: Int {
        nativeCommands.count + handoffCommands.count + excludedTUIOnlyCommands.count
    }

    public let entries: [SlashCommandEntry]
    public let enableSkillCommands: Bool

    public init(
        discoveredCommands: [RPCSlashCommand] = [],
        enableSkillCommands: Bool = true
    ) {
        self.enableSkillCommands = enableSkillCommands

        var rawItems: [(
            id: String,
            name: String,
            description: String?,
            origin: SlashCommandOrigin,
            originDetail: String?,
            sourceInfo: SourceInfo?,
            nativeAction: NativeSlashAction?,
            handoffAction: TerminalHandoffAction?
        )] = []

        for action in Self.nativeCommands {
            rawItems.append((
                id: "native:\(action.rawValue)",
                name: action.rawValue,
                description: action.defaultDescription,
                origin: .native,
                originDetail: "Red Eye",
                sourceInfo: nil,
                nativeAction: action,
                handoffAction: nil
            ))
        }

        for action in Self.handoffCommands {
            rawItems.append((
                id: "handoff:\(action.rawValue)",
                name: action.rawValue,
                description: action.defaultDescription,
                origin: .handoff,
                originDetail: "Terminal only",
                sourceInfo: nil,
                nativeAction: nil,
                handoffAction: action
            ))
        }

        for (index, command) in discoveredCommands.enumerated() {
            let normalized = command.name.lowercased()
            if Self.excludedTUIOnlyCommands.contains(normalized) {
                continue
            }

            let origin: SlashCommandOrigin
            switch command.source {
            case .extension:
                origin = .extension
            case .skill:
                origin = .skill
            case .prompt:
                origin = .template
            }

            let detail = "\(command.sourceInfo.scope.rawValue): \(command.sourceInfo.source)"
            rawItems.append((
                id: "\(origin.rawValue):\(command.name):\(command.sourceInfo.path):\(index)",
                name: command.name,
                description: command.description,
                origin: origin,
                originDetail: detail,
                sourceInfo: command.sourceInfo,
                nativeAction: nil,
                handoffAction: nil
            ))
        }

        var nameCounts: [String: Int] = [:]
        for item in rawItems {
            nameCounts[item.name.lowercased(), default: 0] += 1
        }

        self.entries = rawItems.map { item in
            let isCollision = (nameCounts[item.name.lowercased()] ?? 0) > 1
            return SlashCommandEntry(
                id: item.id,
                name: item.name,
                description: item.description,
                origin: item.origin,
                hasNameCollision: isCollision,
                originDetail: item.originDetail,
                sourceInfo: item.sourceInfo,
                nativeAction: item.nativeAction,
                handoffAction: item.handoffAction
            )
        }
    }

    public func filter(query: String) -> [SlashCommandEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
        let lowerQuery = stripped.lowercased()

        let visibleEntries = entries.filter { entry in
            if entry.origin == .skill && !enableSkillCommands {
                return false
            }
            return true
        }

        if lowerQuery.isEmpty {
            return visibleEntries
        }

        let scored: [(entry: SlashCommandEntry, score: Int)] = visibleEntries.compactMap { entry in
            let lowerName = entry.name.lowercased()
            if lowerName == lowerQuery {
                return (entry, 1_000)
            }
            if lowerName.hasPrefix(lowerQuery) {
                return (entry, 800)
            }
            if lowerName.contains(lowerQuery) {
                return (entry, 600)
            }
            if isSubsequence(lowerQuery, of: lowerName) {
                return (entry, 300)
            }
            if let description = entry.description?.lowercased(), description.contains(lowerQuery) {
                return (entry, 150)
            }
            return nil
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                if lhs.entry.name != rhs.entry.name {
                    return lhs.entry.name.localizedStandardCompare(rhs.entry.name) == .orderedAscending
                }
                return lhs.entry.origin.rawValue < rhs.entry.origin.rawValue
            }
            .map(\.entry)
    }

    public func resolveSubmission(input: String) -> SlashSubmissionResolution {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else {
            return .notASlashCommand
        }

        let afterSlash = trimmed.dropFirst()
        guard !afterSlash.isEmpty else {
            return .notASlashCommand
        }

        let parts = afterSlash.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: { $0.isWhitespace || $0.isNewline })
        let commandToken = String(parts[0])
        let lowerToken = commandToken.lowercased()
        let arguments: String?
        if parts.count > 1 {
            let trimmedArgs = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            arguments = trimmedArgs.isEmpty ? nil : trimmedArgs
        } else {
            arguments = nil
        }

        if Self.excludedTUIOnlyCommands.contains(lowerToken) {
            return .unsupportedTUIOnly(commandName: commandToken)
        }

        if let native = NativeSlashAction(rawValue: lowerToken) {
            return .nativeAction(native, arguments: arguments)
        }

        if let handoff = TerminalHandoffAction(rawValue: lowerToken) {
            return .terminalHandoff(handoff, arguments: arguments)
        }

        if let discovered = entries.first(where: {
            $0.nativeAction == nil &&
            $0.handoffAction == nil &&
            $0.name.lowercased() == lowerToken
        }) {
            return .sendPromptToPi(commandName: discovered.name, rawInput: trimmed)
        }

        return .notASlashCommand
    }

    private func isSubsequence(_ query: String, of target: String) -> Bool {
        var qIndex = query.startIndex
        var tIndex = target.startIndex
        while qIndex < query.endIndex && tIndex < target.endIndex {
            if query[qIndex] == target[tIndex] {
                qIndex = query.index(after: qIndex)
            }
            tIndex = target.index(after: tIndex)
        }
        return qIndex == query.endIndex
    }
}
