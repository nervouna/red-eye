import Foundation

public struct MacShortcutChord: Sendable, Equatable, Hashable {
    public enum Modifier: String, Sendable, Equatable, Hashable, CaseIterable, Comparable {
        case control
        case option
        case shift
        case command

        public static func < (lhs: Modifier, rhs: Modifier) -> Bool {
            lhs.sortOrder < rhs.sortOrder
        }

        private var sortOrder: Int {
            switch self {
            case .control: return 0
            case .option: return 1
            case .shift: return 2
            case .command: return 3
            }
        }

        var symbol: String {
            switch self {
            case .control: return "⌃"
            case .option: return "⌥"
            case .shift: return "⇧"
            case .command: return "⌘"
            }
        }
    }

    public let key: String
    public let modifiers: Set<Modifier>

    public init(key: String, modifiers: Set<Modifier> = []) {
        self.key = key
        self.modifiers = modifiers
    }

    public var canonicalKey: String {
        let sortedMods = modifiers.sorted().map(\.rawValue).joined(separator: "+")
        if sortedMods.isEmpty {
            return key
        }
        return "\(sortedMods)+\(key)"
    }

    public var displayString: String {
        let prefix = modifiers.sorted().map(\.symbol).joined()
        return "\(prefix)\(Self.displayKey(key))"
    }

    private static func displayKey(_ key: String) -> String {
        switch key {
        case "up": return "↑"
        case "down": return "↓"
        case "left": return "←"
        case "right": return "→"
        case "return": return "↩"
        case "tab": return "⇥"
        case "escape": return "⎋"
        case "delete": return "⌫"
        case "forwardDelete": return "⌦"
        case "pageUp": return "⇞"
        case "pageDown": return "⇟"
        case "home": return "↖"
        case "end": return "↘"
        case "space": return "Space"
        default: return key.uppercased()
        }
    }
}

public struct KeybindingActionDescriptor: Sendable, Equatable, Identifiable {
    public let id: String
    public let category: String
    public let defaultMacShortcuts: [MacShortcutChord]

    public init(
        id: String,
        category: String,
        defaultMacShortcuts: [MacShortcutChord]
    ) {
        self.id = id
        self.category = category
        self.defaultMacShortcuts = defaultMacShortcuts
    }
}

public enum ImportedBindingStatus: Sendable, Equatable {
    case defaultBinding
    case disabled
    case custom(representable: [MacShortcutChord], unrepresentable: [String])
}

public struct ImportedKeybinding: Sendable, Equatable {
    public let actionId: String
    public let category: String
    public let rawBindings: [String]?
    public let defaultMacShortcuts: [MacShortcutChord]
    public let status: ImportedBindingStatus

    public init(
        actionId: String,
        category: String,
        rawBindings: [String]?,
        defaultMacShortcuts: [MacShortcutChord],
        status: ImportedBindingStatus
    ) {
        self.actionId = actionId
        self.category = category
        self.rawBindings = rawBindings
        self.defaultMacShortcuts = defaultMacShortcuts
        self.status = status
    }

    public var effectiveMacShortcuts: [MacShortcutChord] {
        switch status {
        case .defaultBinding:
            return defaultMacShortcuts
        case .disabled:
            return []
        case let .custom(representable, _):
            return representable
        }
    }
}

public struct KeybindingConflict: Sendable, Equatable {
    public let chord: MacShortcutChord
    public let actionIds: [String]

    public init(chord: MacShortcutChord, actionIds: [String]) {
        self.chord = chord
        self.actionIds = actionIds
    }
}

public struct KeybindingsImportReport: Sendable, Equatable {
    public let sourceURL: URL?
    public let bindings: [ImportedKeybinding]
    public let unknownActionIds: [String]
    public let conflicts: [KeybindingConflict]
    public let warnings: [String]

    public init(
        sourceURL: URL?,
        bindings: [ImportedKeybinding],
        unknownActionIds: [String],
        conflicts: [KeybindingConflict],
        warnings: [String]
    ) {
        self.sourceURL = sourceURL
        self.bindings = bindings
        self.unknownActionIds = unknownActionIds
        self.conflicts = conflicts
        self.warnings = warnings
    }
}

public enum KeybindingsImportError: Error, Equatable, Sendable {
    case invalidJSON(String)
    case nonObjectRoot
}

public struct PiKeybindingsImporter: Sendable {
    public init() {}

    public func importKeybindings(from fileURL: URL) throws -> KeybindingsImportReport {
        let data = try Data(contentsOf: fileURL)
        return try importKeybindings(data: data, sourceURL: fileURL)
    }

    public func importKeybindings(data: Data, sourceURL: URL? = nil) throws -> KeybindingsImportReport {
        let decoded: JSONValue
        do {
            decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw KeybindingsImportError.invalidJSON(error.localizedDescription)
        }

        guard case let .object(rootObject) = decoded else {
            throw KeybindingsImportError.nonObjectRoot
        }

        let catalog = Self.defaultCatalog
        let knownIds = Set(catalog.map(\.id))
        let unknownActionIds = rootObject.keys
            .filter { !knownIds.contains($0) && $0 != "$schema" }
            .sorted()

        var warnings: [String] = []
        var bindings: [ImportedKeybinding] = []
        bindings.reserveCapacity(catalog.count)

        for descriptor in catalog {
            guard let rawValue = rootObject[descriptor.id] else {
                bindings.append(
                    ImportedKeybinding(
                        actionId: descriptor.id,
                        category: descriptor.category,
                        rawBindings: nil,
                        defaultMacShortcuts: descriptor.defaultMacShortcuts,
                        status: .defaultBinding
                    )
                )
                continue
            }

            let parsed = parseBindingValue(rawValue, actionId: descriptor.id, warnings: &warnings)
            bindings.append(
                ImportedKeybinding(
                    actionId: descriptor.id,
                    category: descriptor.category,
                    rawBindings: parsed.rawStrings,
                    defaultMacShortcuts: descriptor.defaultMacShortcuts,
                    status: parsed.status
                )
            )
        }

        let conflicts = detectConflicts(in: bindings)

        return KeybindingsImportReport(
            sourceURL: sourceURL,
            bindings: bindings,
            unknownActionIds: unknownActionIds,
            conflicts: conflicts,
            warnings: warnings
        )
    }

    private func parseBindingValue(
        _ value: JSONValue,
        actionId: String,
        warnings: inout [String]
    ) -> (rawStrings: [String]?, status: ImportedBindingStatus) {
        switch value {
        case .null:
            return ([], .disabled)
        case let .string(single):
            return classifyBindings([single])
        case let .array(items):
            if items.isEmpty {
                return ([], .disabled)
            }
            var strings: [String] = []
            for item in items {
                if let str = item.stringValue {
                    strings.append(str)
                } else {
                    warnings.append("Ignored non-string binding entry for \(actionId).")
                }
            }
            if strings.isEmpty {
                return ([], .disabled)
            }
            return classifyBindings(strings)
        default:
            warnings.append("Unexpected JSON value type for \(actionId); treating as disabled.")
            return ([], .disabled)
        }
    }

    private func classifyBindings(_ rawStrings: [String]) -> ([String]?, ImportedBindingStatus) {
        var representable: [MacShortcutChord] = []
        var unrepresentable: [String] = []

        for raw in rawStrings {
            if let chord = parseMacChord(raw) {
                representable.append(chord)
            } else {
                unrepresentable.append(raw)
            }
        }

        return (rawStrings, .custom(representable: representable, unrepresentable: unrepresentable))
    }

    public func parseMacChord(_ raw: String) -> MacShortcutChord? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.contains("\u{001B}") || trimmed.hasPrefix("^[") || trimmed.contains(" ") {
            return nil
        }

        let parts = trimmed.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let rawKey = parts.last, !rawKey.isEmpty else {
            return nil
        }

        var modifiers = Set<MacShortcutChord.Modifier>()
        for modToken in parts.dropLast() {
            switch modToken.lowercased() {
            case "ctrl", "control":
                modifiers.insert(.control)
            case "alt", "opt", "option", "meta":
                modifiers.insert(.option)
            case "shift":
                modifiers.insert(.shift)
            case "cmd", "command", "super":
                modifiers.insert(.command)
            default:
                return nil
            }
        }

        guard let normalizedKey = normalizeKeyName(rawKey) else {
            return nil
        }

        return MacShortcutChord(key: normalizedKey, modifiers: modifiers)
    }

    private func normalizeKeyName(_ rawKey: String) -> String? {
        let lower = rawKey.lowercased()
        switch lower {
        case "up", "down", "left", "right", "home", "end", "tab", "space":
            return lower
        case "enter", "return":
            return "return"
        case "esc", "escape":
            return "escape"
        case "backspace":
            return "delete"
        case "delete", "del":
            return "forwardDelete"
        case "pageup", "page_up":
            return "pageUp"
        case "pagedown", "page_down":
            return "pageDown"
        default:
            if rawKey.count == 1, let scalar = lower.unicodeScalars.first, scalar.isASCII, scalar.value >= 0x21 {
                return lower
            }
            return nil
        }
    }

    private func detectConflicts(in bindings: [ImportedKeybinding]) -> [KeybindingConflict] {
        var actionsByCanonicalKey: [String: (chord: MacShortcutChord, actionIds: [String])] = [:]

        for binding in bindings {
            for chord in binding.effectiveMacShortcuts {
                let canonical = chord.canonicalKey
                if var existing = actionsByCanonicalKey[canonical] {
                    if !existing.actionIds.contains(binding.actionId) {
                        existing.actionIds.append(binding.actionId)
                        actionsByCanonicalKey[canonical] = existing
                    }
                } else {
                    actionsByCanonicalKey[canonical] = (chord, [binding.actionId])
                }
            }
        }

        return actionsByCanonicalKey.values
            .filter { $0.actionIds.count > 1 }
            .map { KeybindingConflict(chord: $0.chord, actionIds: $0.actionIds.sorted()) }
            .sorted { $0.chord.canonicalKey < $1.chord.canonicalKey }
    }

    public static let defaultCatalog: [KeybindingActionDescriptor] = [
        // tui.editor (23)
        action("tui.editor.cursorUp", "tui.editor", chord("up")),
        action("tui.editor.cursorDown", "tui.editor", chord("down")),
        action("tui.editor.historyPrevious", "tui.editor", chord("p", .control)),
        action("tui.editor.historyNext", "tui.editor", chord("n", .control)),
        action("tui.editor.cursorLeft", "tui.editor", chord("left")),
        action("tui.editor.cursorRight", "tui.editor", chord("right")),
        action("tui.editor.cursorWordLeft", "tui.editor", chord("left", .option)),
        action("tui.editor.cursorWordRight", "tui.editor", chord("right", .option)),
        action("tui.editor.cursorLineStart", "tui.editor", chord("a", .control)),
        action("tui.editor.cursorLineEnd", "tui.editor", chord("e", .control)),
        action("tui.editor.jumpForward", "tui.editor", chord("]", .control)),
        action("tui.editor.jumpBackward", "tui.editor", chord("]", .control, .option)),
        action("tui.editor.pageUp", "tui.editor", chord("pageUp")),
        action("tui.editor.pageDown", "tui.editor", chord("pageDown")),
        action("tui.editor.deleteCharBackward", "tui.editor", chord("delete")),
        action("tui.editor.deleteCharForward", "tui.editor", chord("forwardDelete")),
        action("tui.editor.deleteWordBackward", "tui.editor", chord("delete", .option)),
        action("tui.editor.deleteWordForward", "tui.editor", chord("forwardDelete", .option)),
        action("tui.editor.deleteToLineStart", "tui.editor", chord("u", .control)),
        action("tui.editor.deleteToLineEnd", "tui.editor", chord("k", .control)),
        action("tui.editor.yank", "tui.editor", chord("y", .control)),
        action("tui.editor.yankPop", "tui.editor", chord("y", .option)),
        action("tui.editor.undo", "tui.editor", chord("z", .command)),

        // tui.input (4)
        action("tui.input.newLine", "tui.input", chord("return", .shift)),
        action("tui.input.submit", "tui.input", chord("return")),
        action("tui.input.tab", "tui.input", chord("tab")),
        action("tui.input.copy", "tui.input", chord("c", .command)),

        // tui.select (6)
        action("tui.select.up", "tui.select", chord("up", .option)),
        action("tui.select.down", "tui.select", chord("down", .option)),
        action("tui.select.pageUp", "tui.select", chord("pageUp", .option)),
        action("tui.select.pageDown", "tui.select", chord("pageDown", .option)),
        action("tui.select.confirm", "tui.select", chord("return", .control)),
        action("tui.select.cancel", "tui.select", chord("escape")),

        // tui.altScreen (14)
        action("tui.altScreen.pageUp", "tui.altScreen", chord("pageUp", .command)),
        action("tui.altScreen.pageDown", "tui.altScreen", chord("pageDown", .command)),
        action("tui.altScreen.halfPageUp", "tui.altScreen", chord("pageUp", .control)),
        action("tui.altScreen.halfPageDown", "tui.altScreen", chord("pageDown", .control)),
        action("tui.altScreen.lineUp", "tui.altScreen", chord("up", .control)),
        action("tui.altScreen.lineDown", "tui.altScreen", chord("down", .control)),
        action("tui.altScreen.previousPrompt", "tui.altScreen", chord("up", .command)),
        action("tui.altScreen.nextPrompt", "tui.altScreen", chord("down", .command)),
        action("tui.altScreen.search", "tui.altScreen", chord("f", .command)),
        action("tui.altScreen.searchNext", "tui.altScreen", chord("g", .command)),
        action("tui.altScreen.searchPrevious", "tui.altScreen", chord("g", .command, .shift)),
        action("tui.altScreen.searchClose", "tui.altScreen", chord("escape", .shift)),
        action("tui.altScreen.top", "tui.altScreen", chord("home", .command)),
        action("tui.altScreen.bottom", "tui.altScreen", chord("end", .command)),

        // app (4)
        action("app.interrupt", "app", chord(".", .command)),
        action("app.clear", "app", chord("k", .command)),
        action("app.exit", "app", chord("q", .command)),
        action("app.suspend", "app", chord("h", .command)),

        // app.editor (1)
        action("app.editor.external", "app.editor", chord("e", .command, .shift)),

        // app.clipboard (1)
        action("app.clipboard.pasteImage", "app.clipboard", chord("v", .command, .shift)),

        // app.session (10)
        action("app.session.new", "app.session", chord("n", .command)),
        action("app.session.tree", "app.session", chord("t", .command, .shift)),
        action("app.session.fork", "app.session", chord("f", .command, .shift)),
        action("app.session.resume", "app.session", chord("o", .command)),
        action("app.session.togglePath", "app.session", chord("p", .command, .option)),
        action("app.session.toggleSort", "app.session", chord("s", .command, .option)),
        action("app.session.toggleNamedFilter", "app.session", chord("n", .command, .option)),
        action("app.session.rename", "app.session", chord("r", .command, .shift)),
        action("app.session.delete", "app.session", chord("delete", .command)),
        action("app.session.deleteNoninvasive", "app.session", chord("delete", .command, .option)),

        // app.model (3)
        action("app.model.select", "app.model", chord("m", .command)),
        action("app.model.cycleForward", "app.model", chord("]", .command, .shift)),
        action("app.model.cycleBackward", "app.model", chord("[", .command, .shift)),

        // app.models (6)
        action("app.models.save", "app.models", chord("s", .command, .shift)),
        action("app.models.enableAll", "app.models", chord("a", .command, .option)),
        action("app.models.clearAll", "app.models", chord("x", .command, .option)),
        action("app.models.toggleProvider", "app.models", chord("p", .command, .shift)),
        action("app.models.reorderUp", "app.models", chord("up", .command, .option)),
        action("app.models.reorderDown", "app.models", chord("down", .command, .option)),

        // app.thinking (3)
        action("app.thinking.cycle", "app.thinking", chord("t", .command, .option)),
        action("app.thinking.save", "app.thinking", chord("t", .control, .option)),
        action("app.thinking.toggle", "app.thinking", chord("t", .command)),

        // app.tools (1)
        action("app.tools.expand", "app.tools", chord("o", .command, .shift)),

        // app.message (3)
        action("app.message.copy", "app.message", chord("c", .command, .shift)),
        action("app.message.followUp", "app.message", chord("return", .option)),
        action("app.message.dequeue", "app.message", chord("delete", .option, .shift)),

        // app.tree (4)
        action("app.tree.foldOrUp", "app.tree", chord("left", .command, .option)),
        action("app.tree.unfoldOrDown", "app.tree", chord("right", .command, .option)),
        action("app.tree.editLabel", "app.tree", chord("l", .command)),
        action("app.tree.toggleLabelTimestamp", "app.tree", chord("l", .command, .option)),

        // app.tree.filter (7)
        action("app.tree.filter.default", "app.tree.filter", chord("1", .command, .option)),
        action("app.tree.filter.noTools", "app.tree.filter", chord("2", .command, .option)),
        action("app.tree.filter.userOnly", "app.tree.filter", chord("3", .command, .option)),
        action("app.tree.filter.labeledOnly", "app.tree.filter", chord("4", .command, .option)),
        action("app.tree.filter.all", "app.tree.filter", chord("5", .command, .option)),
        action("app.tree.filter.cycleForward", "app.tree.filter", chord("]", .command, .option)),
        action("app.tree.filter.cycleBackward", "app.tree.filter", chord("[", .command, .option))
    ]

    private static func action(
        _ id: String,
        _ category: String,
        _ shortcuts: MacShortcutChord...
    ) -> KeybindingActionDescriptor {
        KeybindingActionDescriptor(
            id: id,
            category: category,
            defaultMacShortcuts: shortcuts
        )
    }

    private static func chord(
        _ key: String,
        _ modifiers: MacShortcutChord.Modifier...
    ) -> MacShortcutChord {
        MacShortcutChord(key: key, modifiers: Set(modifiers))
    }
}
