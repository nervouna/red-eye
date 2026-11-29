import Foundation
import RedEyeKit
import Testing

@Suite("PreferencesStore Tests")
struct PreferencesStoreTests {
    @Test("AppPreferences has expected default values")
    func defaultPreferences() {
        let prefs = AppPreferences()
        #expect(prefs.showConversations == true)
        #expect(prefs.conversationsWidth == 250)
        #expect(prefs.showSessionInfo == false)
        #expect(prefs.sessionInfoWidth == 290)
        #expect(prefs.groupingMode == .day)
        #expect(prefs.pinnedReferences.isEmpty)
        #expect(prefs.recentReferences.isEmpty)
        #expect(prefs.customPiExecutablePath == nil)
    }

    @Test("AppPreferences clamps panel widths to valid bounds")
    func widthClamping() {
        let tooNarrow = AppPreferences(
            conversationsWidth: 100,
            sessionInfoWidth: 120
        )
        #expect(tooNarrow.conversationsWidth == 200)
        #expect(tooNarrow.sessionInfoWidth == 240)

        let tooWide = AppPreferences(
            conversationsWidth: 600,
            sessionInfoWidth: 800
        )
        #expect(tooWide.conversationsWidth == 360)
        #expect(tooWide.sessionInfoWidth == 400)

        let inBounds = AppPreferences(
            conversationsWidth: 280,
            sessionInfoWidth: 320
        )
        #expect(inBounds.conversationsWidth == 280)
        #expect(inBounds.sessionInfoWidth == 320)
    }

    @Test("PreferencesStore round-trips preferences atomically")
    func atomicRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyeTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("Nested/preferences.json", isDirectory: false)
        let store = PreferencesStore(fileURL: fileURL)

        let expected = AppPreferences(
            showConversations: false,
            conversationsWidth: 310,
            showSessionInfo: true,
            sessionInfoWidth: 350,
            groupingMode: .workingDirectory,
            pinnedReferences: ["/tmp/session-a.jsonl"],
            recentReferences: ["/tmp/session-b.jsonl", "/tmp/session-c.jsonl"],
            customPiExecutablePath: "/opt/homebrew/bin/pi"
        )

        try store.save(expected)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        let loaded = store.load()
        #expect(loaded == expected)
    }

    @Test("PreferencesStore returns defaults when file is missing")
    func missingFileReturnsDefaults() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyeTests-\(UUID().uuidString)", isDirectory: true)
        let fileURL = tempDir.appendingPathComponent("missing.json", isDirectory: false)
        let store = PreferencesStore(fileURL: fileURL)

        let loaded = store.load()
        #expect(loaded == AppPreferences())
    }

    @Test("PreferencesStore falls back to defaults on corrupt JSON")
    func corruptJSONFallsBackToDefaults() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyeTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let fileURL = tempDir.appendingPathComponent("preferences.json", isDirectory: false)
        try Data("{not valid json".utf8).write(to: fileURL)

        let store = PreferencesStore(fileURL: fileURL)
        let loaded = store.load()
        #expect(loaded == AppPreferences())
    }

    @Test("PreferencesStore clamps out-of-range widths decoded from JSON")
    func decodedWidthsAreClamped() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyeTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let fileURL = tempDir.appendingPathComponent("preferences.json", isDirectory: false)
        let rawJSON = """
        {
          "showConversations": true,
          "conversationsWidth": 50,
          "showSessionInfo": true,
          "sessionInfoWidth": 999,
          "groupingMode": "status"
        }
        """
        try Data(rawJSON.utf8).write(to: fileURL)

        let store = PreferencesStore(fileURL: fileURL)
        let loaded = store.load()
        #expect(loaded.conversationsWidth == 200)
        #expect(loaded.sessionInfoWidth == 400)
        #expect(loaded.groupingMode == .status)
    }

    @Test("PreferencesStore defaults omitted showSessionInfo to false and restores persisted true")
    func omittedShowSessionInfoDefaultsToFalseAndRestoresTrue() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyeTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let fileURL = tempDir.appendingPathComponent("preferences.json", isDirectory: false)
        let legacyJSON = """
        {
          "showConversations": true,
          "conversationsWidth": 250
        }
        """
        try Data(legacyJSON.utf8).write(to: fileURL)

        let store = PreferencesStore(fileURL: fileURL)
        #expect(store.load().showSessionInfo == false)

        try store.save(AppPreferences(showConversations: true, showSessionInfo: true))
        #expect(store.load().showSessionInfo == true)
    }
}
