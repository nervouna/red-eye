import Foundation
@testable import RedEyeKit
import Testing

@Suite("PiAdmin Tests")
struct PiAdminTests {
    private func makeTempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyePiAdminTests-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: - PiSettingsStore

    @Test("PiSettingsStore resolves global and project settings URLs without touching auth.json")
    func settingsURLResolution() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let cwd = URL(fileURLWithPath: "/Users/tester/project", isDirectory: true)

        let defaultGlobal = PiSettingsStore.settingsURL(
            for: .global,
            environment: [:],
            homeDirectory: home
        )
        #expect(defaultGlobal.path == "/Users/tester/.pi/agent/settings.json")

        let customAgentGlobal = PiSettingsStore.settingsURL(
            for: .global,
            environment: ["PI_CODING_AGENT_DIR": "/tmp/custom-pi-agent"],
            homeDirectory: home
        )
        #expect(customAgentGlobal.path == "/tmp/custom-pi-agent/settings.json")

        let project = PiSettingsStore.settingsURL(
            for: .project(workingDirectory: cwd),
            environment: [:],
            homeDirectory: home
        )
        #expect(project.path == "/Users/tester/project/.pi/settings.json")
    }

    @Test("PiSettingsStore targeted update preserves unknown and legacy keys verbatim")
    func settingsRoundTripPreservesUnknownKeys() throws {
        let tempDir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent(".pi/settings.json", isDirectory: false)
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let initialJSON = """
        {
          "$schema": "https://pi.dev/schemas/settings.json",
          "defaultProvider": "anthropic",
          "defaultModel": "claude-sonnet-4-5",
          "queueMode": "one-at-a-time",
          "websockets": true,
          "unknownCustomObject": {
            "nestedFlag": true,
            "items": [1, "two", null]
          },
          "legacyScalar": 42
        }
        """
        try Data(initialJSON.utf8).write(to: settingsURL, options: .atomic)

        let store = PiSettingsStore()
        let patch = PiSettingsPatch(
            defaultProvider: .set("openai"),
            defaultModel: .set("gpt-5"),
            defaultThinkingLevel: .set("high"),
            enabledModels: .set(["openai/gpt-5", "anthropic/claude-sonnet-4-5"]),
            steeringMode: .set("all"),
            followUpMode: .set("one-at-a-time"),
            hideThinkingBlock: .set(true),
            compaction: .set(["enabled": .bool(true), "reserveTokens": .number(16384)]),
            retry: .set(["enabled": .bool(true), "maxRetries": .number(3)])
        )

        let writeResult = try store.update(fileURL: settingsURL, patch: patch)
        guard case let .updated(updatedURL, updatedObject) = writeResult else {
            Issue.record("Expected .updated result, got \(writeResult)")
            return
        }
        #expect(updatedURL == settingsURL)
        #expect(updatedObject["defaultProvider"] == .string("openai"))
        #expect(updatedObject["defaultModel"] == .string("gpt-5"))
        #expect(updatedObject["defaultThinkingLevel"] == .string("high"))
        #expect(updatedObject["hideThinkingBlock"] == .bool(true))

        let loadResult = store.load(fileURL: settingsURL)
        guard case let .loaded(_, reloaded) = loadResult else {
            Issue.record("Expected .loaded result, got \(loadResult)")
            return
        }

        #expect(reloaded["$schema"] == .string("https://pi.dev/schemas/settings.json"))
        #expect(reloaded["queueMode"] == .string("one-at-a-time"))
        #expect(reloaded["websockets"] == .bool(true))
        #expect(reloaded["legacyScalar"] == .number(42))
        #expect(reloaded["unknownCustomObject"] == .object([
            "nestedFlag": .bool(true),
            "items": .array([.number(1), .string("two"), .null])
        ]))
        #expect(reloaded["enabledModels"] == .array([
            .string("openai/gpt-5"),
            .string("anthropic/claude-sonnet-4-5")
        ]))
        #expect(reloaded["compaction"] == .object([
            "enabled": .bool(true),
            "reserveTokens": .number(16384)
        ]))
        #expect(reloaded["retry"] == .object([
            "enabled": .bool(true),
            "maxRetries": .number(3)
        ]))
    }

    @Test("PiSettingsStore refuses to rewrite malformed or non-object JSON")
    func settingsMalformedJSONReturnsExternalEditor() throws {
        let tempDir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let malformedURL = tempDir.appendingPathComponent("malformed.json", isDirectory: false)
        let malformedText = "{ invalid json"
        try Data(malformedText.utf8).write(to: malformedURL, options: .atomic)

        let store = PiSettingsStore()
        let loadMalformed = store.load(fileURL: malformedURL)
        guard case let .requiresExternalEditor(url1, reason1) = loadMalformed else {
            Issue.record("Expected .requiresExternalEditor for malformed JSON")
            return
        }
        #expect(url1 == malformedURL)
        #expect(!reason1.isEmpty)

        let updateMalformed = try store.update(
            fileURL: malformedURL,
            patch: PiSettingsPatch(defaultModel: .set("gpt-5"))
        )
        guard case .requiresExternalEditor = updateMalformed else {
            Issue.record("Expected .requiresExternalEditor on update of malformed JSON")
            return
        }
        #expect(try String(contentsOf: malformedURL, encoding: .utf8) == malformedText)

        let arrayURL = tempDir.appendingPathComponent("array.json", isDirectory: false)
        let arrayText = "[1, 2, 3]"
        try Data(arrayText.utf8).write(to: arrayURL, options: .atomic)

        let updateArray = try store.update(
            fileURL: arrayURL,
            patch: PiSettingsPatch(defaultModel: .set("gpt-5"))
        )
        guard case let .requiresExternalEditor(url2, reason2) = updateArray else {
            Issue.record("Expected .requiresExternalEditor for non-object JSON")
            return
        }
        #expect(url2 == arrayURL)
        #expect(!reason2.isEmpty)
        #expect(try String(contentsOf: arrayURL, encoding: .utf8) == arrayText)
    }

    @Test("PiSettingsStore deep-merges nested objects such as compaction")
    func settingsDeepMergesNestedObjects() throws {
        let tempDir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent(".pi/settings.json", isDirectory: false)
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let initialJSON = """
        {
          "compaction": {
            "enabled": true,
            "keepRecentTokens": 20000,
            "modelOverrides": {
              "anthropic/claude-sonnet-4-5": {
                "reserveTokens": 8192,
                "customHint": "preserve"
              }
            },
            "customNested": {
              "alpha": 1,
              "beta": "keep"
            }
          }
        }
        """
        try Data(initialJSON.utf8).write(to: settingsURL, options: .atomic)

        let store = PiSettingsStore()
        let patch = PiSettingsPatch(
            compaction: .set([
                "enabled": .bool(false),
                "modelOverrides": .object([
                    "anthropic/claude-sonnet-4-5": .object([
                        "reserveTokens": .number(4096)
                    ])
                ])
            ])
        )

        let result = try store.update(fileURL: settingsURL, patch: patch)
        guard case let .updated(_, updated) = result else {
            Issue.record("Expected .updated result, got \(result)")
            return
        }

        #expect(updated["compaction"] == .object([
            "enabled": .bool(false),
            "keepRecentTokens": .number(20000),
            "modelOverrides": .object([
                "anthropic/claude-sonnet-4-5": .object([
                    "reserveTokens": .number(4096),
                    "customHint": .string("preserve")
                ])
            ]),
            "customNested": .object([
                "alpha": .number(1),
                "beta": .string("keep")
            ])
        ]))
    }

    // MARK: - PiCLIHandoffService

    @Test("PiCLIHandoffService builds non-secret CLI argv and rejects secret subcommands")
    func cliArgvConstructionAndSecretRejection() throws {
        let service = PiCLIHandoffService()

        #expect(try service.buildArguments(for: .authCheck()) == ["auth", "check", "--json", "--no-refresh"])
        #expect(
            try service.buildArguments(for: .authCheck(provider: "anthropic", model: "claude-sonnet-4-5"))
                == ["auth", "check", "--json", "--no-refresh", "--provider", "anthropic", "--model", "claude-sonnet-4-5"]
        )
        #expect(try service.buildArguments(for: .list) == ["list"])
        #expect(try service.buildArguments(for: .install(source: "npm:my-ext", local: true)) == ["install", "npm:my-ext", "--local"])
        #expect(try service.buildArguments(for: .remove(source: "npm:my-ext", local: false)) == ["remove", "npm:my-ext"])
        #expect(try service.buildArguments(for: .update(target: .all, force: false)) == ["update", "--all"])
        #expect(try service.buildArguments(for: .mcpList) == ["mcp", "list", "--json"])
        #expect(try service.buildArguments(for: .help) == ["--help"])

        let forbiddenArgLists: [[String]] = [
            ["auth", "check", "--credentials"],
            ["auth", "print-api-key"],
            ["auth", "print-bearer-token"],
            ["auth", "check", "--json", "--credentials=true"],
            ["--api-key", "sk-secret"]
        ]

        for args in forbiddenArgLists {
            #expect(throws: PiCLIBuildError.self) {
                try service.validateRawArguments(args)
            }
        }
    }

    @Test("PiCLIHandoffService builds TerminalHandoffPlan with writer-close and ephemeral warnings")
    func terminalHandoffPlans() {
        let service = PiCLIHandoffService()
        let cwd = URL(fileURLWithPath: "/tmp/workspace", isDirectory: true)
        let sessionFile = URL(fileURLWithPath: "/tmp/sessions/s1.jsonl", isDirectory: false)

        let mutatingOps: [TerminalHandoffOperation] = [
            .tree,
            .importSession,
            .reload,
            .oversizedHistory(reason: "History exceeds 32 MiB")
        ]

        for op in mutatingOps {
            let plan = service.buildTerminalHandoff(
                operation: op,
                workingDirectory: cwd,
                sessionFile: sessionFile
            )
            #expect(plan.workingDirectory == cwd)
            #expect(plan.sessionFile == sessionFile)
            #expect(plan.requiresClosingGUIWriter == true)
            #expect(plan.commandDisplay.contains("/tmp/workspace"))
            #expect(plan.commandDisplay.contains("/tmp/sessions/s1.jsonl"))
        }

        let nonMutatingOps: [TerminalHandoffOperation] = [
            .login,
            .share,
            .bug,
            .mcpManager,
            .llamaManager,
            .trust
        ]

        for op in nonMutatingOps {
            let plan = service.buildTerminalHandoff(
                operation: op,
                workingDirectory: cwd,
                sessionFile: sessionFile
            )
            #expect(plan.requiresClosingGUIWriter == false)
        }

        let ephemeralPlan = service.buildTerminalHandoff(
            operation: .tree,
            workingDirectory: cwd,
            sessionFile: nil
        )
        #expect(ephemeralPlan.sessionFile == nil)
        #expect(!ephemeralPlan.warnings.isEmpty)
        #expect(ephemeralPlan.warnings.contains { $0.localizedCaseInsensitiveContains("ephemeral") })
    }

    // MARK: - ActiveBranchJSONLExporter

    @Test("ActiveBranchJSONLExporter exports active branch excluding abandoned siblings")
    func activeBranchExportExcludesSiblings() throws {
        let tempDir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let sourceURL = tempDir.appendingPathComponent("session.jsonl", isDirectory: false)
        let destURL = tempDir.appendingPathComponent("exported/active-branch.jsonl", isDirectory: false)

        let lines = [
            #"{"type":"session","version":3,"id":"sess-123","timestamp":"2026-01-01T00:00:00Z","cwd":"/tmp/project"}"#,
            #"{"type":"message","id":"e1","parentId":null,"message":{"role":"user","content":"Root"}}"#,
            #"{"type":"message","id":"e2-abandoned","parentId":"e1","message":{"role":"assistant","content":"Old branch"}}"#,
            #"{"type":"message","id":"e3-abandoned-child","parentId":"e2-abandoned","message":{"role":"user","content":"Follow up on old"}}"#,
            #"{"type":"message","id":"e4-active","parentId":"e1","message":{"role":"assistant","content":"Active branch"}}"#,
            #"{"type":"label","id":"e5-label","parentId":"e4-active","label":"checkpoint"}"#,
            #"{"type":"message","id":"e6-leaf","parentId":"e5-label","message":{"role":"user","content":"Latest"}}"#
        ]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: sourceURL, options: .atomic)

        let exporter = ActiveBranchJSONLExporter()
        let result = try exporter.exportActiveBranch(
            from: sourceURL,
            to: destURL,
            leafId: "e6-leaf"
        )

        #expect(result.sessionId == "sess-123")
        #expect(result.leafId == "e6-leaf")
        #expect(result.exportedEntryCount == 4)
        #expect(result.totalSourceEntries == 6)

        let exportedContent = try String(contentsOf: destURL, encoding: .utf8)
        let exportedLines = exportedContent
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)

        #expect(exportedLines.count == 5)
        #expect(exportedLines[0].contains(#""type":"session""#))
        #expect(exportedLines[0].contains(#""version":3"#))
        #expect(exportedLines[1].contains(#""id":"e1""#))
        #expect(exportedLines[2].contains(#""id":"e4-active""#))
        #expect(exportedLines[3].contains(#""id":"e5-label""#))
        #expect(exportedLines[4].contains(#""id":"e6-leaf""#))
        #expect(!exportedContent.contains("e2-abandoned"))
        #expect(!exportedContent.contains("e3-abandoned-child"))
    }

    @Test("ActiveBranchJSONLExporter rejects oversized and corrupt sources")
    func activeBranchRejectsOversizedAndCorrupt() throws {
        let tempDir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let oversizeURL = tempDir.appendingPathComponent("oversize.jsonl", isDirectory: false)
        let destURL = tempDir.appendingPathComponent("out.jsonl", isDirectory: false)

        let header = #"{"type":"session","version":3,"id":"sess-big","timestamp":"2026-01-01T00:00:00Z","cwd":"/tmp"}"#
        let entry = #"{"type":"message","id":"e1","parentId":null,"message":{"role":"user","content":"Hello world"}}"#
        let payload = Data((header + "\n" + entry + "\n").utf8)
        try payload.write(to: oversizeURL, options: .atomic)

        let exporter = ActiveBranchJSONLExporter()
        #expect(throws: ActiveBranchExportError.self) {
            try exporter.exportActiveBranch(
                from: oversizeURL,
                to: destURL,
                maxFileBytes: 32
            )
        }
        #expect(!FileManager.default.fileExists(atPath: destURL.path))

        let corruptURL = tempDir.appendingPathComponent("corrupt.jsonl", isDirectory: false)
        let corruptPayload = header + "\n" + #"{"type":"message","id":"e1","parentId":"missing-parent"}"# + "\n"
        try Data(corruptPayload.utf8).write(to: corruptURL, options: .atomic)

        #expect(throws: ActiveBranchExportError.self) {
            try exporter.exportActiveBranch(from: corruptURL, to: destURL)
        }
    }

    @Test("ActiveBranchJSONLExporter refuses overwriting source file or symlink alias")
    func activeBranchRefusesSameSourceAndSymlinkDestination() throws {
        let tempDir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let sourceURL = tempDir.appendingPathComponent("session.jsonl", isDirectory: false)
        let symlinkURL = tempDir.appendingPathComponent("session-alias.jsonl", isDirectory: false)

        let lines = [
            #"{"type":"session","version":3,"id":"sess-same","timestamp":"2026-01-01T00:00:00Z","cwd":"/tmp"}"#,
            #"{"type":"message","id":"e1","parentId":null,"message":{"role":"user","content":"Root"}}"#,
            #"{"type":"message","id":"e2-abandoned","parentId":"e1","message":{"role":"assistant","content":"Old"}}"#,
            #"{"type":"message","id":"e3-active","parentId":"e1","message":{"role":"assistant","content":"New"}}"#
        ]
        let originalData = Data((lines.joined(separator: "\n") + "\n").utf8)
        try originalData.write(to: sourceURL, options: .atomic)
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: sourceURL)

        let exporter = ActiveBranchJSONLExporter()

        #expect(throws: ActiveBranchExportError.destinationMatchesSource) {
            try exporter.exportActiveBranch(from: sourceURL, to: sourceURL)
        }
        #expect(try Data(contentsOf: sourceURL) == originalData)

        #expect(throws: ActiveBranchExportError.destinationMatchesSource) {
            try exporter.exportActiveBranch(from: sourceURL, to: symlinkURL)
        }
        #expect(try Data(contentsOf: sourceURL) == originalData)
    }

    // MARK: - PiKeybindingsImporter

    @Test("PiKeybindingsImporter catalogs all 90 Pi 1.7.0 action IDs")
    func keybindingsCatalogsAll90Actions() {
        let catalog = PiKeybindingsImporter.defaultCatalog
        #expect(catalog.count == 90)
        #expect(Set(catalog.map(\.id)).count == 90)
        #expect(catalog.contains { $0.id == "tui.editor.cursorUp" })
        #expect(catalog.contains { $0.id == "app.tree.filter.cycleBackward" })
        #expect(catalog.contains { $0.id == "app.session.deleteNoninvasive" })
    }

    @Test("PiKeybindingsImporter imports custom, disabled, unrepresentable, and conflicting bindings read-only")
    func keybindingsImportAndConflictDetection() throws {
        let tempDir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let keybindingsURL = tempDir.appendingPathComponent("keybindings.json", isDirectory: false)
        let rawJSON = """
        {
          "tui.editor.undo": null,
          "app.exit": [],
          "app.session.new": "ctrl+k",
          "app.session.fork": ["ctrl+k", "\\u001b[1;5A"],
          "unknown.custom.action": "ctrl+shift+z"
        }
        """
        let originalData = Data(rawJSON.utf8)
        try originalData.write(to: keybindingsURL, options: .atomic)

        let importer = PiKeybindingsImporter()
        let report = try importer.importKeybindings(from: keybindingsURL)

        #expect(report.bindings.count == 90)
        #expect(report.unknownActionIds == ["unknown.custom.action"])

        let undoBinding = report.bindings.first { $0.actionId == "tui.editor.undo" }
        #expect(undoBinding?.status == .disabled)
        #expect(undoBinding?.effectiveMacShortcuts.isEmpty == true)

        let exitBinding = report.bindings.first { $0.actionId == "app.exit" }
        #expect(exitBinding?.status == .disabled)

        let forkBinding = report.bindings.first { $0.actionId == "app.session.fork" }
        if case let .custom(representable, unrepresentable) = forkBinding?.status {
            #expect(representable.count == 1)
            #expect(representable.first?.key == "k")
            #expect(representable.first?.modifiers == [.control])
            #expect(unrepresentable == ["\u{001b}[1;5A"])
        } else {
            Issue.record("Expected .custom status for app.session.fork")
        }

        let conflict = report.conflicts.first { $0.chord.key == "k" && $0.chord.modifiers == [.control] }
        #expect(conflict != nil)
        #expect(conflict?.actionIds == ["app.session.fork", "app.session.new", "tui.editor.deleteToLineEnd"])

        let afterData = try Data(contentsOf: keybindingsURL)
        #expect(afterData == originalData)
    }

    @Test("Settings tabs, trust options, and delivery labels use human language")
    func settingsTabsAndHumanLabels() {
        #expect(SettingsTab.allCases == [.general, .defaults, .shortcuts, .trust])
        #expect(SettingsTab.allCases.map(\.title) == [
            "General",
            "Models & Behavior",
            "Shortcuts",
            "Advanced"
        ])
        #expect(LaunchTrust.allCases.map(\.rawValue) == [
            "Use Pi Default",
            "Approve for Next Session",
            "Decline for Next Session"
        ])
        #expect(QueueDeliveryOption.displayLabel(for: "one-at-a-time") == "One message at a time")
        #expect(QueueDeliveryOption.displayLabel(for: "all") == "All queued messages at once")
    }

    @Test("Shortcut catalog groups all 90 Pi actions plus Red Eye app shortcuts")
    func shortcutCatalogGroupsAllActions() {
        let groups = KeyboardShortcutsCatalog.groupedSections(query: "", report: nil)
        let piRows = groups.filter { !$0.isAppSection }.flatMap(\.items)
        #expect(piRows.count == 90)
        #expect(groups.first?.isAppSection == true)
        #expect(groups.first?.items.contains { $0.title == "Show/Hide Inspector" } == true)
    }
}
