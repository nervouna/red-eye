import Foundation
@testable import RedEyeKit
import Testing

@Suite("Composer Engine Tests")
struct ComposerEngineTests {
    @Test("ComposerAttachment distinguishes path reference, text file, and image")
    func attachmentKindsHaveDistinctIdentitiesAndValues() {
        let fileURL = URL(fileURLWithPath: "/tmp/workspace/Sources/App.swift")
        let pathRef = ComposerAttachment.pathReference(fileURL, displayPath: "Sources/App.swift")
        let textFile = ComposerAttachment.textFile(fileURL, content: "struct App {}", byteCount: 13)
        let imageID = UUID()
        let image = ComposerAttachment.image(
            id: imageID,
            filename: "shot.png",
            mimeType: "image/png",
            base64Data: "iVBORw0KGgo=",
            byteCount: 8
        )

        #expect(pathRef != textFile)
        #expect(textFile != image)
        #expect(pathRef != image)
        #expect(Set([pathRef.id, textFile.id, image.id]).count == 3)
    }

    @Test("ComposerAttachment enforces text file and image byte limits")
    func attachmentByteLimitsEnforced() throws {
        let limits = ComposerAttachmentLimits(maxTextFileBytes: 16, maxImageBytes: 12)
        let textURL = URL(fileURLWithPath: "/tmp/notes.txt")

        let validText = try ComposerAttachmentValidator.makeTextFile(
            url: textURL,
            data: Data("hello world".utf8),
            limits: limits
        )
        if case let .textFile(url, content, byteCount) = validText {
            #expect(url == textURL)
            #expect(content == "hello world")
            #expect(byteCount == 11)
        } else {
            Issue.record("Expected textFile attachment")
        }

        #expect(throws: ComposerAttachmentError.textFileTooLarge(filename: "notes.txt", byteCount: 17, limit: 16)) {
            try ComposerAttachmentValidator.makeTextFile(
                url: textURL,
                data: Data(repeating: 0x61, count: 17),
                limits: limits
            )
        }

        #expect(throws: ComposerAttachmentError.imageTooLarge(filename: "big.png", byteCount: 13, limit: 12)) {
            try ComposerAttachmentValidator.makeImage(
                filename: "big.png",
                mimeType: "image/png",
                data: Data(repeating: 0x01, count: 13),
                limits: limits,
                policy: ComposerImagePolicy(blockImages: false, modelSupportsImages: true)
            )
        }
    }

    @Test("ComposerAttachment rejects images when blocked or unsupported by model")
    func imagePolicyGuardsThrowActionableErrors() throws {
        let sampleData = Data([0x89, 0x50, 0x4E, 0x47])

        #expect(throws: ComposerAttachmentError.imagesBlockedBySettings) {
            try ComposerAttachmentValidator.makeImage(
                filename: "blocked.png",
                mimeType: "image/png",
                data: sampleData,
                policy: ComposerImagePolicy(blockImages: true, modelSupportsImages: true)
            )
        }

        #expect(throws: ComposerAttachmentError.modelDoesNotSupportImages) {
            try ComposerAttachmentValidator.makeImage(
                filename: "unsupported.png",
                mimeType: "image/png",
                data: sampleData,
                policy: ComposerImagePolicy(blockImages: false, modelSupportsImages: false)
            )
        }

        let attached = try ComposerAttachmentValidator.makeImage(
            filename: "ok.png",
            mimeType: "image/png",
            data: sampleData,
            policy: ComposerImagePolicy(blockImages: false, modelSupportsImages: true)
        )

        #expect(throws: ComposerAttachmentError.modelDoesNotSupportImages) {
            try ComposerAttachmentValidator.composePrompt(
                text: "Inspect this",
                attachments: [attached],
                policy: ComposerImagePolicy(blockImages: false, modelSupportsImages: false)
            )
        }
    }

    @Test("ComposerAttachment composes prompt message and PiImageContent array")
    func composePromptBuildsMessageAndImages() throws {
        let imageData = Data("png-bytes".utf8)
        let image = try ComposerAttachmentValidator.makeImage(
            filename: "diagram.png",
            mimeType: "image/png",
            data: imageData
        )
        let textFile = ComposerAttachment.textFile(
            URL(fileURLWithPath: "/tmp/repo/README.md"),
            content: "# Hello",
            byteCount: 7
        )
        let pathRef = ComposerAttachment.pathReference(
            URL(fileURLWithPath: "/tmp/repo/Sources/Main.swift"),
            displayPath: "Sources/Main.swift"
        )

        let payload = try ComposerAttachmentValidator.composePrompt(
            text: "Please review",
            attachments: [pathRef, textFile, image]
        )

        #expect(payload.message.contains("Please review"))
        #expect(payload.message.contains("Sources/Main.swift"))
        #expect(payload.message.contains("# Hello"))
        #expect(payload.images == [PiImageContent(data: imageData.base64EncodedString(), mimeType: "image/png")])

        let command = payload.makeRPCCommand(streamingBehavior: .followUp)
        #expect(command == .prompt(
            message: payload.message,
            images: payload.images,
            streamingBehavior: .followUp
        ))
    }

    @Test("ComposerAttachment only deduplicates standalone boundary-delimited path references")
    func composePromptRespectsPathReferenceTokenBoundaries() throws {
        let pathRef = ComposerAttachment.pathReference(
            URL(fileURLWithPath: "/tmp/repo/app.swift"),
            displayPath: "app.swift"
        )

        let substringBodyPayload = try ComposerAttachmentValidator.composePrompt(
            text: "Review myapp.swift",
            attachments: [pathRef]
        )
        #expect(substringBodyPayload.message == "Review myapp.swift\n\nReferenced files:\n- app.swift")

        let standalonePayload = try ComposerAttachmentValidator.composePrompt(
            text: "Review app.swift",
            attachments: [pathRef]
        )
        #expect(standalonePayload.message == "Review app.swift")

        let atPrefixedPayload = try ComposerAttachmentValidator.composePrompt(
            text: "Review @app.swift",
            attachments: [pathRef]
        )
        #expect(atPrefixedPayload.message == "Review @app.swift")
    }

    @Test("AtPathSearcher finds workspace files and skips ignored directories")
    func atPathSearcherFindsFilesAndSkipsIgnoredDirectories() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("redeye-at-search-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sourcesDir = root.appendingPathComponent("Sources", isDirectory: true)
        let gitDir = root.appendingPathComponent(".git", isDirectory: true)
        let buildDir = root.appendingPathComponent(".build", isDirectory: true)
        let nodeModulesDir = root.appendingPathComponent("node_modules", isDirectory: true)
        let derivedDir = root.appendingPathComponent("DerivedData", isDirectory: true)
        for dir in [sourcesDir, gitDir, buildDir, nodeModulesDir, derivedDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        try Data("a".utf8).write(to: sourcesDir.appendingPathComponent("ComposerView.swift"))
        try Data("b".utf8).write(to: sourcesDir.appendingPathComponent("ContextRing.swift"))
        try Data("c".utf8).write(to: gitDir.appendingPathComponent("ComposerConfig"))
        try Data("d".utf8).write(to: buildDir.appendingPathComponent("ComposerBuild.swift"))
        try Data("e".utf8).write(to: nodeModulesDir.appendingPathComponent("ComposerPkg.js"))
        try Data("f".utf8).write(to: derivedDir.appendingPathComponent("ComposerDerived.swift"))

        let searcher = AtPathSearcher()
        let results = try await searcher.search(query: "Composer", in: root)
        let paths = results.map(\.relativePath)

        #expect(paths == ["Sources/ComposerView.swift"])
    }

    @Test("AtPathSearcher ranks prefix and basename matches and caps results")
    func atPathSearcherRanksAndCapsResults() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("redeye-at-rank-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("1".utf8).write(to: root.appendingPathComponent("App.swift"))
        try Data("2".utf8).write(to: root.appendingPathComponent("AppDelegate.swift"))
        try Data("3".utf8).write(to: root.appendingPathComponent("MyAppHelper.swift"))
        for index in 0..<60 {
            try Data("x".utf8).write(to: root.appendingPathComponent("File\(index).swift"))
        }

        let searcher = AtPathSearcher()
        let appResults = try await searcher.search(query: "App", in: root)
        #expect(appResults.first?.relativePath == "App.swift")
        #expect(appResults.count == 3)

        let capped = try await searcher.search(query: "", in: root, maxResults: 50)
        #expect(capped.count == 50)
    }

    @Test("AtPathSearcher respects task cancellation")
    func atPathSearcherRespectsCancellation() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("redeye-at-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("1".utf8).write(to: root.appendingPathComponent("Alpha.swift"))

        let task = Task {
            try await Task.sleep(nanoseconds: 50_000_000)
            return try await AtPathSearcher().search(query: "Alpha", in: root)
        }
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }
    }

    @Test("AtPathSearcher extracts and replaces active @query token")
    func atPathTokenExtractionAndReplacement() {
        let draft = "Check @Comp in Sources"
        let cursor = draft.index(draft.startIndex, offsetBy: 11)
        let token = AtPathSearcher.extractToken(in: draft, cursorIndex: cursor)

        #expect(token?.query == "Comp")
        #expect(token.map { String(draft[$0.range]) } == "@Comp")

        let replaced = AtPathSearcher.applyPathReferenceReplacement(
            in: draft,
            token: token!,
            relativePath: "Sources/Composer.swift"
        )
        #expect(replaced.text == "Check @Sources/Composer.swift  in Sources")

        let emailDraft = "Contact user@example.com"
        let emailToken = AtPathSearcher.extractToken(in: emailDraft, cursorIndex: emailDraft.endIndex)
        #expect(emailToken == nil)
    }

    @Test("SlashCommandPalette accounts for all 29 Pi 1.7.0 commands")
    func slashPaletteAccountsForAll29PiCommands() {
        #expect(SlashCommandPalette.nativeCommands.count == 18)
        #expect(SlashCommandPalette.handoffCommands.count == 9)
        #expect(SlashCommandPalette.excludedTUIOnlyCommands.count == 2)
        #expect(SlashCommandPalette.totalKnownPiCommandsCount == 29)

        let palette = SlashCommandPalette()
        for excluded in ["arminsayshi", "dementedelves"] {
            #expect(palette.resolveSubmission(input: "/\(excluded)") == .unsupportedTUIOnly(commandName: excluded))
            #expect(palette.filter(query: excluded).isEmpty)
        }

        for handoff in SlashCommandPalette.handoffCommands {
            let resolution = palette.resolveSubmission(input: "/\(handoff.rawValue)")
            #expect(resolution == .terminalHandoff(handoff, arguments: nil))
        }

        for native in SlashCommandPalette.nativeCommands {
            let resolution = palette.resolveSubmission(input: "/\(native.rawValue)")
            #expect(resolution == .nativeAction(native, arguments: nil))
        }
    }

    @Test("SlashCommandPalette merges Pi get_commands with collision origin labels")
    func slashPaletteMergesDiscoveredCommandsWithCollisionOrigin() throws {
        let sourceJSON = """
        {"path":"/repo/.pi/extensions/review.ts","source":"project","scope":"project","origin":"top-level"}
        """
        let commandsJSON = """
        [
            {"name":"compact","description":"Custom compact extension","source":"extension","sourceInfo":\(sourceJSON)},
            {"name":"review:1","description":"Review PR","source":"extension","sourceInfo":\(sourceJSON)},
            {"name":"deploy","description":"Deploy template","source":"prompt","sourceInfo":\(sourceJSON)}
        ]
        """
        let discovered = try JSONDecoder().decode([RPCSlashCommand].self, from: Data(commandsJSON.utf8))

        let palette = SlashCommandPalette(discoveredCommands: discovered)
        let compactMatches = palette.filter(query: "compact")

        #expect(compactMatches.count == 2)
        #expect(compactMatches.allSatisfy { $0.hasNameCollision })
        let origins: Set<SlashCommandOrigin> = Set(compactMatches.map { $0.origin })
        #expect(origins == [.native, .extension])

        let reviewResolution = palette.resolveSubmission(input: "/review:1 --strict")
        #expect(reviewResolution == .sendPromptToPi(commandName: "review:1", rawInput: "/review:1 --strict"))
    }

    @Test("SlashCommandPalette respects enableSkillCommands visibility while allowing manual invocation")
    func slashPaletteSkillVisibilityAndManualInvocation() throws {
        let skillCommandJSON = """
        {
            "name": "skill:audit",
            "description": "Audit tests",
            "source": "skill",
            "sourceInfo": {
                "path": "/repo/.agents/skills/audit/SKILL.md",
                "source": "project",
                "scope": "project",
                "origin": "top-level"
            }
        }
        """
        let skillCommand = try JSONDecoder().decode(RPCSlashCommand.self, from: Data(skillCommandJSON.utf8))

        let hiddenPalette = SlashCommandPalette(
            discoveredCommands: [skillCommand],
            enableSkillCommands: false
        )
        #expect(hiddenPalette.filter(query: "skill").isEmpty)
        #expect(hiddenPalette.resolveSubmission(input: "/skill:audit") == .sendPromptToPi(
            commandName: "skill:audit",
            rawInput: "/skill:audit"
        ))

        let visiblePalette = SlashCommandPalette(
            discoveredCommands: [skillCommand],
            enableSkillCommands: true
        )
        #expect(visiblePalette.filter(query: "skill").count == 1)
    }

    @Test("ContextUsageSnapshot returns nil percent when unknown and never 0%")
    func contextUsageUnknownReturnsNilPercent() throws {
        let empty = ContextUsageSnapshot.empty
        #expect(!empty.hasUsageMetrics)
        #expect(empty.percent == nil)
        #expect(ContextUsageSnapshot(usedTokens: 0, contextWindow: 100).hasUsageMetrics)
        #expect(empty.ringDisplayText == "-")
        #expect(empty.accessibleLabel == "Context not available")

        let unknownTokensJSON = """
        {
            "sessionFile": null,
            "sessionId": "s1",
            "userMessages": 2,
            "assistantMessages": 2,
            "toolCalls": 1,
            "toolResults": 1,
            "totalMessages": 6,
            "tokens": {"input": 5000, "output": 1000, "cacheRead": 0, "cacheWrite": 0, "total": 6000},
            "cost": 0.05,
            "contextUsage": {"tokens": null, "contextWindow": 128000, "percent": 0}
        }
        """
        let unknownTokensStats = try JSONDecoder().decode(SessionStats.self, from: Data(unknownTokensJSON.utf8))

        let updated = empty.updating(from: unknownTokensStats)
        #expect(updated.hasUsageMetrics)
        #expect(updated.percent == nil)
        #expect(updated.accessibleLabel == "Context not available")
        #expect(updated.lifetimeUsage?.totalTokens == 6000)
    }

    @Test("ContextUsageSnapshot computes clamped percent and clears on invalidation")
    func contextUsageComputesClampedPercentAndInvalidates() throws {
        let statsJSON = """
        {
            "sessionFile": "/tmp/s1.jsonl",
            "sessionId": "s1",
            "userMessages": 3,
            "assistantMessages": 3,
            "toolCalls": 2,
            "toolResults": 2,
            "totalMessages": 10,
            "tokens": {"input": 100000, "output": 20000, "cacheRead": 5000, "cacheWrite": 0, "total": 125000},
            "cost": 0.42,
            "contextUsage": {"tokens": 25600, "contextWindow": 128000, "percent": null}
        }
        """
        let stats = try JSONDecoder().decode(SessionStats.self, from: Data(statsJSON.utf8))

        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = ContextUsageSnapshot.empty.updating(
            from: stats,
            selectedModel: "router/auto",
            answeringModel: "claude-sonnet-4",
            now: timestamp
        )

        #expect(snapshot.usedTokens == 25_600)
        #expect(snapshot.contextWindow == 128_000)
        #expect(snapshot.percent == 20.0)
        #expect(snapshot.isStale == false)
        #expect(snapshot.lastUpdated == timestamp)
        #expect(snapshot.selectedModel == "router/auto")
        #expect(snapshot.answeringModel == "claude-sonnet-4")
        #expect(snapshot.lifetimeUsage?.totalTokens == 125_000)

        let invalidated = snapshot.invalidated(reason: .modelChanged, newSelectedModel: "gpt-5")
        #expect(invalidated.percent == nil)
        #expect(invalidated.usedTokens == nil)
        #expect(invalidated.contextWindow == nil)
        #expect(invalidated.isStale == true)
        #expect(invalidated.invalidationReason == .modelChanged)
        #expect(invalidated.selectedModel == "gpt-5")
        #expect(invalidated.lifetimeUsage?.totalTokens == 125_000)
        #expect(invalidated.accessibleLabel == "Context not available")
    }

    @Test("CompletionNavigation clamps and wraps selection indices")
    func completionNavigationClampsAndWraps() {
        #expect(CompletionNavigation.move(current: nil, count: 0, delta: 1) == nil)
        #expect(CompletionNavigation.move(current: nil, count: 3, delta: 1) == 0)
        #expect(CompletionNavigation.move(current: nil, count: 3, delta: -1) == 2)
        #expect(CompletionNavigation.move(current: 0, count: 3, delta: -1) == 2)
        #expect(CompletionNavigation.move(current: 2, count: 3, delta: 1) == 0)
        #expect(CompletionNavigation.move(current: 1, count: 3, delta: 1) == 2)

        #expect(CompletionNavigation.clamp(nil, count: 3) == nil)
        #expect(CompletionNavigation.clamp(0, count: 0) == nil)
        #expect(CompletionNavigation.clamp(5, count: 3) == 2)
        #expect(CompletionNavigation.clamp(-1, count: 3) == 0)
        #expect(CompletionNavigation.clamp(1, count: 3) == 1)
    }

    @MainActor
    @Test("CompletionController preserves valid selection when query narrows without changing matched IDs")
    func completionControllerPreservesSelectionAcrossUnchangedIDs() {
        let controller = CompletionController()
        controller.isPresented = true
        controller.updateItems(count: 1)
        #expect(controller.highlightedIndex == 0)

        let queryA = ComposerPopoversView.Completion.slash(query: "/sett")
        let queryB = ComposerPopoversView.Completion.slash(query: "/setti")
        #expect(queryB.hasSameKind(as: queryA))

        controller.updateItems(count: 1)
        #expect(controller.highlightedIndex == 0)
        #expect(controller.handle(.accept) == true)
        #expect(controller.acceptRequestID == 1)

        controller.updateItems(count: 3)
        #expect(controller.handle(.moveDown) == true)
        #expect(controller.highlightedIndex == 1)
        controller.updateItems(count: 1)
        #expect(controller.highlightedIndex == 0)
        #expect(controller.handle(.accept) == true)
        #expect(controller.acceptRequestID == 2)
    }

    @Test("ComposerEditorLayout clamps height between min, soft-wrap growth, and max")
    func composerEditorLayoutClampsHeight() {
        #expect(ComposerEditorLayout.clampedHeight(measuredTextHeight: 17, verticalInset: 12) == 44)
        #expect(ComposerEditorLayout.clampedHeight(measuredTextHeight: 0, verticalInset: 12) == 44)
        #expect(ComposerEditorLayout.clampedHeight(measuredTextHeight: 72.3, verticalInset: 12) == 85)
        #expect(ComposerEditorLayout.clampedHeight(measuredTextHeight: 220, verticalInset: 12) == 180)
    }
}
