import Foundation
import RedEyeKit
import Testing

@Suite("SessionLibrary Tests")
struct SessionLibraryTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RedEyeLibraryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSessionFile(
        at url: URL,
        sessionId: String,
        cwd: String,
        timestamp: String = "2025-05-01T10:00:00.000Z",
        extraLines: [String] = [],
        modificationDate: Date? = nil
    ) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let header = #"{"type":"session","version":3,"id":"\#(sessionId)","timestamp":"\#(timestamp)","cwd":"\#(cwd)"}"#
        let allLines = [header] + extraLines
        let content = allLines.joined(separator: "\n") + "\n"
        try Data(content.utf8).write(to: url)
        if let modificationDate {
            try FileManager.default.setAttributes(
                [.modificationDate: modificationDate],
                ofItemAtPath: url.path
            )
        }
    }

    private func makeRow(
        filePath: String? = nil,
        profileRoot: String = "/tmp/sessions",
        draftHandle: SessionHandle? = nil,
        sessionId: String? = nil,
        workingDirectory: URL? = nil,
        title: String = "Conversation",
        hasExplicitName: Bool = false,
        isEphemeral: Bool = false,
        isMissingFile: Bool = false,
        isPinned: Bool = false,
        status: LibraryConversationStatus = .saved,
        lastUpdated: Date,
        createdAt: Date? = nil,
        hasActiveWorker: Bool = false,
        hasUnreadableMetadata: Bool = false,
        hasMissingWorkspace: Bool = false
    ) -> LibraryConversationRow {
        let identity: LibrarySessionIdentity
        let sessionFile: URL?
        if let draftHandle {
            identity = .draft(draftHandle)
            sessionFile = nil
        } else {
            let path = filePath ?? "/tmp/sessions/\(UUID().uuidString).jsonl"
            identity = .saved(profileRoot: profileRoot, canonicalFilePath: path)
            sessionFile = URL(fileURLWithPath: path)
        }
        return LibraryConversationRow(
            identity: identity,
            sessionId: sessionId,
            sessionFile: sessionFile,
            workingDirectory: workingDirectory,
            title: title,
            hasExplicitName: hasExplicitName,
            isEphemeral: isEphemeral,
            isMissingFile: isMissingFile,
            isPinned: isPinned,
            status: status,
            lastUpdated: lastUpdated,
            createdAt: createdAt ?? lastUpdated,
            hasActiveWorker: hasActiveWorker,
            hasUnreadableMetadata: hasUnreadableMetadata,
            hasMissingWorkspace: hasMissingWorkspace
        )
    }

    @Test("Identity distinguishes two saved files with the same Pi sessionId")
    func identityDistinguishesSameSessionId() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootA = tempDir.appendingPathComponent("rootA", isDirectory: true)
        let rootB = tempDir.appendingPathComponent("rootB", isDirectory: true)
        let fileA = rootA.appendingPathComponent("a.jsonl")
        let fileB = rootB.appendingPathComponent("b.jsonl")

        let sharedId = "11111111-2222-3333-4444-555555555555"
        try writeSessionFile(at: fileA, sessionId: sharedId, cwd: "/tmp/projA")
        try writeSessionFile(at: fileB, sessionId: sharedId, cwd: "/tmp/projB")

        let idA = LibrarySessionIdentity.saved(
            profileRoot: LibrarySessionIdentity.canonicalPath(for: rootA),
            canonicalFilePath: LibrarySessionIdentity.canonicalPath(for: fileA)
        )
        let idB = LibrarySessionIdentity.saved(
            profileRoot: LibrarySessionIdentity.canonicalPath(for: rootB),
            canonicalFilePath: LibrarySessionIdentity.canonicalPath(for: fileB)
        )

        #expect(idA != idB)

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let rowA = LibraryConversationRow(
            identity: idA,
            sessionId: sharedId,
            sessionFile: fileA,
            workingDirectory: URL(fileURLWithPath: "/tmp/projA"),
            title: "Session A",
            status: .saved,
            lastUpdated: now
        )
        let rowB = LibraryConversationRow(
            identity: idB,
            sessionId: sharedId,
            sessionFile: fileB,
            workingDirectory: URL(fileURLWithPath: "/tmp/projB"),
            title: "Session B",
            status: .saved,
            lastUpdated: now.addingTimeInterval(-10)
        )

        let sections = SessionLibraryOrganizer.organize(
            rows: [rowA, rowB],
            groupingMode: .day,
            now: now
        )
        #expect(sections.count == 1)
        #expect(sections[0].rows.count == 2)
    }

    @Test("Fallback title follows explicit name, first user line, short ID, and New Conversation")
    func fallbackTitlePrecedence() {
        let named = LibraryConversationRow.resolvedTitle(
            explicitName: "  Release Checklist  ",
            firstUserLine: "ignored",
            sessionId: "abcdef12-3456",
            isDraft: false
        )
        #expect(named.title == "Release Checklist")
        #expect(named.hasExplicitName == true)

        let fromUser = LibraryConversationRow.resolvedTitle(
            explicitName: nil,
            firstUserLine: "/tmp/login.png shows the timeout.\nSecond line",
            sessionId: "abcdef12-3456",
            isDraft: false
        )
        #expect(fromUser.title == "/tmp/login.png shows the timeout.")
        #expect(fromUser.hasExplicitName == false)

        let fromId = LibraryConversationRow.resolvedTitle(
            explicitName: "   ",
            firstUserLine: nil,
            sessionId: "abcdef12-3456-7890",
            isDraft: false
        )
        #expect(fromId.title == "abcdef12")
        #expect(fromId.hasExplicitName == false)

        let draft = LibraryConversationRow.resolvedTitle(
            explicitName: nil,
            firstUserLine: nil,
            sessionId: nil,
            isDraft: true
        )
        #expect(draft.title == "New Conversation")
        #expect(draft.hasExplicitName == false)
    }

    @Test("Fallback titles skip standalone local paths", arguments: [
        "/var/folders/ab/pi-clipboard-123.png",
        "/tmp/report.txt",
        "~/Pictures/reference image.heic",
        "~/Documents/reference notes.txt",
        "/Users/example/reference.JPEG"
    ])
    func fallbackTitleSkipsLocalPaths(path: String) {
        let withProse = LibraryConversationRow.resolvedTitle(
            explicitName: nil,
            firstUserLine: "\(path)\n\nExplain this screenshot.",
            sessionId: "abcdef12",
            isDraft: false
        )
        #expect(withProse.title == "Explain this screenshot.")
        #expect(!withProse.hasExplicitName)

        let pathsOnly = LibraryConversationRow.resolvedTitle(
            explicitName: nil,
            firstUserLine: "\(path)\n/tmp/pi-clipboard-456.png",
            sessionId: "abcdef12",
            isDraft: false
        )
        #expect(pathsOnly.title == "Image attachment")
        #expect(!pathsOnly.hasExplicitName)
    }

    @Test("Pinned rows appear once in Pinned across all modes and unpin restores original group")
    func pinnedExtractionAcrossModes() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!

        let now = Date(timeIntervalSince1970: 1_746_100_800)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!

        let pinnedRow = makeRow(
            filePath: "/tmp/sessions/pinned.jsonl",
            workingDirectory: URL(fileURLWithPath: "/tmp/client/web"),
            title: "Pinned Yesterday",
            isPinned: true,
            status: .saved,
            lastUpdated: yesterday
        )
        let todayRow = makeRow(
            filePath: "/tmp/sessions/today.jsonl",
            workingDirectory: URL(fileURLWithPath: "/tmp/server/web"),
            title: "Today Work",
            isPinned: false,
            status: .working,
            lastUpdated: now
        )

        for mode in ConversationGroupingMode.allCases {
            let sections = SessionLibraryOrganizer.organize(
                rows: [pinnedRow, todayRow],
                groupingMode: mode,
                calendar: calendar,
                now: now
            )
            #expect(sections.first?.isPinnedSection == true)
            #expect(sections.first?.title == "Pinned")
            #expect(sections.first?.rows.map(\.title) == ["Pinned Yesterday"])

            let allTitles = sections.flatMap { $0.rows.map(\.title) }
            #expect(allTitles.count == 2)
            #expect(allTitles.filter { $0 == "Pinned Yesterday" }.count == 1)
        }

        let unpinnedRow = makeRow(
            filePath: "/tmp/sessions/pinned.jsonl",
            workingDirectory: URL(fileURLWithPath: "/tmp/client/web"),
            title: "Pinned Yesterday",
            isPinned: false,
            status: .saved,
            lastUpdated: yesterday
        )
        let restoredSections = SessionLibraryOrganizer.organize(
            rows: [unpinnedRow, todayRow],
            groupingMode: .day,
            calendar: calendar,
            now: now
        )
        #expect(restoredSections.allSatisfy { !$0.isPinnedSection })
        #expect(restoredSections.map(\.title) == ["Today", "Yesterday"])
        #expect(restoredSections[1].rows.first?.lastUpdated == yesterday)
    }

    @Test("Day grouping uses local calendar dates and rebuckets on date or timezone change")
    func calendarDayBucketing() throws {
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(identifier: "UTC")!

        let components = DateComponents(year: 2025, month: 5, day: 10, hour: 1, minute: 0)
        let nowUTC = try #require(utcCalendar.date(from: components))
        let twoHoursEarlier = nowUTC.addingTimeInterval(-2 * 3600)
        let threeDaysEarlier = nowUTC.addingTimeInterval(-3 * 24 * 3600)

        let recentRow = makeRow(
            filePath: "/tmp/sessions/recent.jsonl",
            title: "Late Night",
            lastUpdated: twoHoursEarlier
        )
        let currentRow = makeRow(
            filePath: "/tmp/sessions/current.jsonl",
            title: "Morning",
            lastUpdated: nowUTC
        )
        let olderRow = makeRow(
            filePath: "/tmp/sessions/older.jsonl",
            title: "Older",
            lastUpdated: threeDaysEarlier
        )

        let utcSections = SessionLibraryOrganizer.organize(
            rows: [recentRow, currentRow, olderRow],
            groupingMode: .day,
            calendar: utcCalendar,
            now: nowUTC
        )
        #expect(utcSections.count == 3)
        #expect(utcSections[0].title == "Today")
        #expect(utcSections[0].rows.map(\.title) == ["Morning"])
        #expect(utcSections[1].title == "Yesterday")
        #expect(utcSections[1].rows.map(\.title) == ["Late Night"])

        var tokyoCalendar = Calendar(identifier: .gregorian)
        tokyoCalendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!

        let tokyoSections = SessionLibraryOrganizer.organize(
            rows: [recentRow, currentRow, olderRow],
            groupingMode: .day,
            calendar: tokyoCalendar,
            now: nowUTC
        )
        #expect(tokyoSections[0].title == "Today")
        #expect(tokyoSections[0].rows.map(\.title) == ["Morning", "Late Night"])
    }

    @Test("Working Directory grouping disambiguates shared basenames and handles unbound/unreadable rows")
    func workingDirectoryGroupingAndDisambiguation() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let clientWeb = makeRow(
            filePath: "/tmp/sessions/1.jsonl",
            workingDirectory: URL(fileURLWithPath: "/Users/dev/client/web"),
            title: "Client Task",
            lastUpdated: now
        )
        let serverWeb = makeRow(
            filePath: "/tmp/sessions/2.jsonl",
            workingDirectory: URL(fileURLWithPath: "/Users/dev/server/web"),
            title: "Server Task",
            lastUpdated: now.addingTimeInterval(-60)
        )
        let uniqueDir = makeRow(
            filePath: "/tmp/sessions/3.jsonl",
            workingDirectory: URL(fileURLWithPath: "/Users/dev/docs"),
            title: "Docs Task",
            lastUpdated: now.addingTimeInterval(-120)
        )
        let unboundDraft = makeRow(
            draftHandle: SessionHandle(),
            workingDirectory: nil,
            title: "New Conversation",
            status: .draft,
            lastUpdated: now.addingTimeInterval(-180)
        )
        let unreadableRow = makeRow(
            filePath: "/tmp/sessions/4.jsonl",
            workingDirectory: nil,
            title: "Corrupt",
            status: .saved,
            lastUpdated: now.addingTimeInterval(-240),
            hasUnreadableMetadata: true
        )

        let sections = SessionLibraryOrganizer.organize(
            rows: [unreadableRow, serverWeb, unboundDraft, clientWeb, uniqueDir],
            groupingMode: .workingDirectory,
            now: now
        )

        #expect(sections.map(\.title) == [
            "client/web",
            "server/web",
            "docs",
            "No workspace yet",
            "Unknown directory"
        ])
    }

    @Test("Status grouping follows fixed precedence order")
    func statusGroupingOrder() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let rows: [LibraryConversationRow] = [
            makeRow(filePath: "/tmp/s/saved.jsonl", title: "Saved", status: .saved, lastUpdated: now),
            makeRow(draftHandle: SessionHandle(), title: "Draft", status: .draft, lastUpdated: now),
            makeRow(filePath: "/tmp/s/ready.jsonl", title: "Ready", status: .ready, lastUpdated: now),
            makeRow(filePath: "/tmp/s/working.jsonl", title: "Working", status: .working, lastUpdated: now),
            makeRow(filePath: "/tmp/s/interrupted.jsonl", title: "Interrupted", status: .interrupted, lastUpdated: now),
            makeRow(filePath: "/tmp/s/needs.jsonl", title: "Needs", status: .needsInput, lastUpdated: now)
        ]

        let sections = SessionLibraryOrganizer.organize(
            rows: rows,
            groupingMode: .status,
            now: now
        )

        #expect(sections.map(\.title) == [
            "Needs Input",
            "Interrupted",
            "Working",
            "Ready",
            "Draft",
            "Saved"
        ])
    }

    @Test("Discovery scanner reads V3 headers across roots, handles unreadable roots, and flags missing pins")
    func discoveryScannerMultipleRootsAndMissingPins() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rootA = tempDir.appendingPathComponent("rootA", isDirectory: true)
        let rootB = tempDir.appendingPathComponent("rootB", isDirectory: true)
        let missingRoot = tempDir.appendingPathComponent("does-not-exist", isDirectory: true)

        let file1 = rootA.appendingPathComponent("proj/s1.jsonl")
        let file2 = rootB.appendingPathComponent("s2.jsonl")
        let missingPinPath = rootA.appendingPathComponent("deleted-pin.jsonl").path

        try writeSessionFile(
            at: file1,
            sessionId: "11111111-1111-1111-1111-111111111111",
            cwd: "/tmp/alpha",
            extraLines: [
                #"{"type":"message","id":"m1","parentId":null,"timestamp":"2025-05-01T10:00:01.000Z","message":{"role":"user","content":"First user prompt"}}"#,
                #"{"type":"session_info","id":"i1","parentId":"m1","timestamp":"2025-05-01T10:00:02.000Z","name":"Named Session"}"#
            ]
        )
        try writeSessionFile(
            at: file2,
            sessionId: "22222222-2222-2222-2222-222222222222",
            cwd: "/tmp/beta",
            extraLines: [
                #"{"type":"message","id":"m2","parentId":null,"timestamp":"2025-05-01T10:00:01.000Z","message":{"role":"user","content":[{"type":"text","text":"Block array prompt"}]}}"#
            ]
        )

        let scanner = SessionDiscoveryScanner()
        var collected: [LibraryConversationRow] = []
        var unreadableRoots: [URL] = []
        var completed = false

        for await batch in await scanner.discover(
            roots: [rootA, rootB, missingRoot],
            pinnedReferences: [file1.path, missingPinPath],
            batchSize: 1
        ) {
            collected.append(contentsOf: batch.rows)
            unreadableRoots = batch.unreadableRoots
            completed = batch.isComplete
        }

        #expect(completed == true)
        #expect(unreadableRoots == [missingRoot])
        #expect(collected.count == 3)

        let named = try #require(collected.first { $0.sessionId == "11111111-1111-1111-1111-111111111111" })
        #expect(named.title == "Named Session")
        #expect(named.hasExplicitName == true)
        #expect(named.isPinned == true)
        #expect(named.workingDirectory?.path == "/tmp/alpha")

        let blockUser = try #require(collected.first { $0.sessionId == "22222222-2222-2222-2222-222222222222" })
        #expect(blockUser.title == "Block array prompt")
        #expect(blockUser.hasExplicitName == false)
        #expect(blockUser.isPinned == false)

        let missingPin = try #require(collected.first { $0.isMissingFile })
        #expect(missingPin.isPinned == true)
        #expect(missingPin.sessionFile?.path == missingPinPath)
    }

    @Test("Discovery scanner pauses on cancellation and resumes without duplicating rows")
    func discoveryScannerCancellationAndResume() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let root = tempDir.appendingPathComponent("sessions", isDirectory: true)
        for index in 0..<6 {
            let file = root.appendingPathComponent("session-\(index).jsonl")
            try writeSessionFile(
                at: file,
                sessionId: "00000000-0000-0000-0000-00000000000\(index)",
                cwd: "/tmp/proj"
            )
        }

        let scanner = SessionDiscoveryScanner()
        let task = Task {
            var collected: [LibraryConversationRow] = []
            for await batch in await scanner.discover(roots: [root], batchSize: 2) {
                collected.append(contentsOf: batch.rows)
                if collected.count >= 2 {
                    break
                }
            }
            return collected
        }
        let firstPassRows = await task.value

        #expect(firstPassRows.count == 2)

        var resumedRows: [LibraryConversationRow] = []
        var isComplete = false
        for await batch in await scanner.discover(roots: [root], batchSize: 2) {
            resumedRows.append(contentsOf: batch.rows)
            isComplete = batch.isComplete
        }

        #expect(isComplete == true)
        let combined = firstPassRows + resumedRows
        #expect(combined.count == 6)
        let uniqueIds = Set(combined.map(\.identity))
        #expect(uniqueIds.count == 6)
    }

    @Test("Discovery scanner only marks consumed batches as discovered when consumer stops after batch 1")
    func discoveryScannerPullBasedBatchConsumption() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let root = tempDir.appendingPathComponent("sessions", isDirectory: true)
        for index in 0..<20 {
            let file = root.appendingPathComponent(String(format: "session-%02d.jsonl", index))
            try writeSessionFile(
                at: file,
                sessionId: String(format: "00000000-0000-0000-0000-%012d", index),
                cwd: "/tmp/proj"
            )
        }

        let scanner = SessionDiscoveryScanner()
        let firstTask = Task {
            var collected: [LibraryConversationRow] = []
            for await batch in await scanner.discover(roots: [root], batchSize: 2) {
                collected.append(contentsOf: batch.rows)
                break
            }
            return collected
        }
        let firstBatchRows = await firstTask.value
        #expect(firstBatchRows.count == 2)

        try await Task.sleep(for: .milliseconds(50))

        var resumedRows: [LibraryConversationRow] = []
        var isComplete = false
        for await batch in await scanner.discover(roots: [root], batchSize: 2) {
            resumedRows.append(contentsOf: batch.rows)
            isComplete = batch.isComplete
        }

        #expect(isComplete == true)
        #expect(resumedRows.count == 18)

        let combined = firstBatchRows + resumedRows
        #expect(combined.count == 20)
        #expect(Set(combined.map(\.identity)).count == 20)
    }

    @Test("Default session roots honor PI_CODING_AGENT_SESSION_DIR and PI_CODING_AGENT_DIR")
    func defaultSessionRootsResolution() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

        let explicitSessionDir = SessionDiscoveryScanner.defaultSessionRoots(
            environment: [
                "PI_CODING_AGENT_SESSION_DIR": "/custom/sessions",
                "PI_CODING_AGENT_DIR": "/ignored/agent"
            ],
            homeDirectory: home
        )
        #expect(explicitSessionDir.map(\.path) == ["/custom/sessions"])

        let agentDir = SessionDiscoveryScanner.defaultSessionRoots(
            environment: ["PI_CODING_AGENT_DIR": "/custom/agent"],
            homeDirectory: home
        )
        #expect(agentDir.map(\.path) == ["/custom/agent/sessions"])

        let defaultDir = SessionDiscoveryScanner.defaultSessionRoots(
            environment: [:],
            homeDirectory: home,
            extraRoots: [URL(fileURLWithPath: "/extra/archive", isDirectory: true)]
        )
        #expect(defaultDir.map(\.path) == ["/Users/tester/.pi/agent/sessions", "/extra/archive"])
    }

    @Test("Search filters support named-only, current-directory, exact phrase, regex, and invalid regex")
    func searchFiltersAndModes() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let alphaDir = URL(fileURLWithPath: "/tmp/alpha")
        let betaDir = URL(fileURLWithPath: "/tmp/beta")

        let row1 = makeRow(
            filePath: "/tmp/s/1.jsonl",
            workingDirectory: alphaDir,
            title: "Fix login timeout",
            hasExplicitName: true,
            lastUpdated: now.addingTimeInterval(-100),
            createdAt: now.addingTimeInterval(-500)
        )
        let row2 = makeRow(
            filePath: "/tmp/s/2.jsonl",
            workingDirectory: betaDir,
            title: "login retry investigation",
            hasExplicitName: false,
            lastUpdated: now,
            createdAt: now.addingTimeInterval(-1000)
        )
        let row3 = makeRow(
            filePath: "/tmp/s/3.jsonl",
            workingDirectory: alphaDir,
            title: "Database migration",
            hasExplicitName: true,
            lastUpdated: now.addingTimeInterval(-50),
            createdAt: now.addingTimeInterval(-50)
        )

        let namedOnly = SessionLibraryOrganizer.organize(
            rows: [row1, row2, row3],
            groupingMode: .day,
            searchOptions: LibrarySearchOptions(query: "login", namedOnly: true),
            now: now
        )
        #expect(namedOnly.flatMap(\.rows).map(\.title) == ["Fix login timeout"])

        let dirFiltered = SessionLibraryOrganizer.organize(
            rows: [row1, row2, row3],
            groupingMode: .day,
            searchOptions: LibrarySearchOptions(currentDirectoryOnly: betaDir),
            now: now
        )
        #expect(dirFiltered.flatMap(\.rows).map(\.title) == ["login retry investigation"])

        let exactPhrase = SessionLibraryOrganizer.organize(
            rows: [row1, row2, row3],
            groupingMode: .day,
            searchOptions: LibrarySearchOptions(query: "\"login timeout\""),
            now: now
        )
        #expect(exactPhrase.flatMap(\.rows).map(\.title) == ["Fix login timeout"])

        let regexMatch = SessionLibraryOrganizer.organize(
            rows: [row1, row2, row3],
            groupingMode: .day,
            searchOptions: LibrarySearchOptions(query: "^Fix\\s+login", useRegex: true),
            now: now
        )
        #expect(regexMatch.flatMap(\.rows).map(\.title) == ["Fix login timeout"])

        let invalidRegex = SessionLibraryOrganizer.organize(
            rows: [row1, row2, row3],
            groupingMode: .day,
            searchOptions: LibrarySearchOptions(query: "[unclosed", useRegex: true),
            now: now
        )
        #expect(invalidRegex.isEmpty)

        let threadOrder = SessionLibraryOrganizer.organize(
            rows: [row1, row3],
            groupingMode: .day,
            searchOptions: LibrarySearchOptions(sortOrder: .thread),
            now: now
        )
        #expect(threadOrder.flatMap(\.rows).map(\.title) == ["Database migration", "Fix login timeout"])
    }

    @Test("Content searcher finds matches with bounded limits and reports truncation")
    func boundedContentSearch() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("a.jsonl")
        let fileB = tempDir.appendingPathComponent("b.jsonl")

        let padding = String(repeating: "x", count: 400)
        try writeSessionFile(
            at: fileA,
            sessionId: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
            cwd: "/tmp/a",
            extraLines: [
                #"{"type":"message","id":"1","parentId":null,"timestamp":"2025-05-01T10:00:01.000Z","message":{"role":"user","content":"needle in small file"}}"#
            ]
        )
        try writeSessionFile(
            at: fileB,
            sessionId: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
            cwd: "/tmp/b",
            extraLines: [
                #"{"type":"message","id":"2","parentId":null,"timestamp":"2025-05-01T10:00:01.000Z","message":{"role":"user","content":"\#(padding)"}}"#,
                #"{"type":"message","id":"3","parentId":"2","timestamp":"2025-05-01T10:00:02.000Z","message":{"role":"user","content":"needle after limit"}}"#
            ]
        )

        let rowA = makeRow(filePath: fileA.path, title: "A", lastUpdated: Date())
        let rowB = makeRow(filePath: fileB.path, title: "B", lastUpdated: Date())

        let searcher = SessionContentSearcher(maxBytesPerFile: 320, maxMatchesPerFile: 5, maxTotalMatches: 20)
        let result = await searcher.search(rows: [rowA, rowB], query: "needle")

        #expect(result.matches.count == 1)
        #expect(result.matches.first?.identity == rowA.identity)
        #expect(result.truncatedFiles == 1)
        #expect(result.isComplete == false)
    }

    @Test("Content searcher stops immediately and returns incomplete when called from a cancelled task")
    func contentSearcherRespectsTaskCancellation() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("a.jsonl")
        try writeSessionFile(
            at: fileA,
            sessionId: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
            cwd: "/tmp/a",
            extraLines: [
                #"{"type":"message","id":"1","parentId":null,"timestamp":"2025-05-01T10:00:01.000Z","message":{"role":"user","content":"needle in file"}}"#
            ]
        )

        let rowA = makeRow(filePath: fileA.path, title: "A", lastUpdated: Date())
        let searcher = SessionContentSearcher()

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await searcher.search(rows: [rowA], query: "needle")
        }
        let result = await task.value

        #expect(result.isComplete == false)
        #expect(result.matches.isEmpty)
    }

    @Test("Safe trash refuses active or ephemeral sessions and trashes closed saved files")
    func safeTrashHelper() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("closed.jsonl")
        try writeSessionFile(at: fileURL, sessionId: "cccccccc-cccc-cccc-cccc-cccccccccccc", cwd: "/tmp/c")

        let activeRow = makeRow(
            filePath: fileURL.path,
            title: "Active",
            status: .working,
            lastUpdated: Date(),
            hasActiveWorker: true
        )
        #expect(throws: SessionTrashError.cannotTrashActiveSession) {
            try SessionFileOperations.trashClosedSession(row: activeRow) { _ in nil }
        }

        let closedRow = makeRow(
            filePath: fileURL.path,
            title: "Closed",
            status: .saved,
            lastUpdated: Date(),
            hasActiveWorker: false
        )
        #expect(throws: SessionTrashError.cannotTrashActiveSession) {
            try SessionFileOperations.trashClosedSession(
                row: closedRow,
                activeWorkerFiles: [fileURL.path]
            ) { _ in nil }
        }

        let ephemeralRow = makeRow(
            draftHandle: SessionHandle(),
            title: "Ephemeral",
            isEphemeral: true,
            status: .draft,
            lastUpdated: Date()
        )
        #expect(throws: SessionTrashError.cannotTrashEphemeralSession) {
            try SessionFileOperations.trashClosedSession(row: ephemeralRow) { _ in nil }
        }

        let trashDir = tempDir.appendingPathComponent("Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)

        let trashedURL = try SessionFileOperations.trashClosedSession(row: closedRow) { url in
            let destination = trashDir.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }

        #expect(trashedURL?.lastPathComponent == "closed.jsonl")
        #expect(FileManager.default.fileExists(atPath: fileURL.path) == false)
        #expect(FileManager.default.fileExists(atPath: trashDir.appendingPathComponent("closed.jsonl").path) == true)
    }

    @Test("Directories named *.jsonl are ignored by discovery and rejected by trashClosedSession")
    func directoryNamedJsonlIgnoredAndRejected() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let root = tempDir.appendingPathComponent("sessions", isDirectory: true)
        let fakeDir = root.appendingPathComponent("fake.jsonl", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeDir, withIntermediateDirectories: true)

        let validFile = root.appendingPathComponent("valid.jsonl")
        try writeSessionFile(
            at: validFile,
            sessionId: "dddddddd-dddd-dddd-dddd-dddddddddddd",
            cwd: "/tmp/d"
        )

        let scanner = SessionDiscoveryScanner()
        var discovered: [LibraryConversationRow] = []
        for await batch in await scanner.discover(roots: [root]) {
            discovered.append(contentsOf: batch.rows)
        }

        #expect(discovered.count == 1)
        #expect(discovered.first?.sessionFile?.lastPathComponent == "valid.jsonl")

        let fakeRow = makeRow(
            filePath: fakeDir.path,
            title: "Fake Directory",
            status: .saved,
            lastUpdated: Date(),
            hasActiveWorker: false
        )
        #expect(throws: SessionTrashError.notARegularFile) {
            try SessionFileOperations.trashClosedSession(row: fakeRow) { _ in nil }
        }
    }

    @Test("Unreadable subdirectory inside a readable root is reported in unreadableRoots")
    func unreadableSubdirectoryReported() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let root = tempDir.appendingPathComponent("sessions", isDirectory: true)
        let readableFile = root.appendingPathComponent("readable.jsonl")
        try writeSessionFile(
            at: readableFile,
            sessionId: "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee",
            cwd: "/tmp/e"
        )

        let unreadableSubdir = root.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: unreadableSubdir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: unreadableSubdir.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: unreadableSubdir.path
            )
        }

        let scanner = SessionDiscoveryScanner()
        var discovered: [LibraryConversationRow] = []
        var unreadableRoots: [URL] = []
        var completed = false

        for await batch in await scanner.discover(roots: [root]) {
            discovered.append(contentsOf: batch.rows)
            unreadableRoots = batch.unreadableRoots
            completed = batch.isComplete
        }

        #expect(completed == true)
        #expect(discovered.count == 1)
        #expect(discovered.first?.sessionFile?.lastPathComponent == "readable.jsonl")

        let unreadableCanonical = Set(
            unreadableRoots.map { LibrarySessionIdentity.canonicalPath(for: $0) }
        )
        #expect(unreadableCanonical.contains(LibrarySessionIdentity.canonicalPath(for: unreadableSubdir)))
    }

    @Test("Cancelling discovery early stops cleanly")
    func earlyCancellationStopsCleanly() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let root = tempDir.appendingPathComponent("sessions", isDirectory: true)
        for index in 0..<10 {
            let file = root.appendingPathComponent("session-\(index).jsonl")
            try writeSessionFile(
                at: file,
                sessionId: String(format: "ffffffff-ffff-ffff-ffff-%012d", index),
                cwd: "/tmp/f"
            )
        }

        let scanner = SessionDiscoveryScanner()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var rows: [LibraryConversationRow] = []
            for await batch in await scanner.discover(roots: [root], batchSize: 1) {
                rows.append(contentsOf: batch.rows)
            }
            return rows
        }

        let rows = await task.value
        #expect(rows.isEmpty)
    }

    @Test("Discovery scanner flags missing or absent working directories and clears when directory exists")
    func discoveryFlagsMissingWorkspaces() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let existingWorkspace = tempDir.appendingPathComponent("existing-workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: existingWorkspace, withIntermediateDirectories: true)
        let missingWorkspace = tempDir.appendingPathComponent("missing-workspace", isDirectory: true)
        let regularFile = tempDir.appendingPathComponent("not-a-directory.txt")
        try Data("x".utf8).write(to: regularFile)

        let root = tempDir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        try writeSessionFile(
            at: root.appendingPathComponent("valid.jsonl"),
            sessionId: "11111111-1111-1111-1111-111111111111",
            cwd: existingWorkspace.path
        )
        try writeSessionFile(
            at: root.appendingPathComponent("missing.jsonl"),
            sessionId: "22222222-2222-2222-2222-222222222222",
            cwd: missingWorkspace.path
        )
        try writeSessionFile(
            at: root.appendingPathComponent("file-cwd.jsonl"),
            sessionId: "33333333-3333-3333-3333-333333333333",
            cwd: regularFile.path
        )
        let noCwdFile = root.appendingPathComponent("no-cwd.jsonl")
        try Data(#"{"type":"session","version":3,"id":"44444444-4444-4444-4444-444444444444","timestamp":"2026-04-15T10:00:00Z"}"#.utf8)
            .write(to: noCwdFile)

        let scanner = SessionDiscoveryScanner()
        var discovered: [LibraryConversationRow] = []
        for await batch in await scanner.discover(roots: [root]) {
            discovered.append(contentsOf: batch.rows)
        }

        let byFile = Dictionary(uniqueKeysWithValues: discovered.compactMap { row in
            row.sessionFile.map { ($0.lastPathComponent, row) }
        })

        #expect(byFile["valid.jsonl"]?.hasMissingWorkspace == false)
        #expect(byFile["missing.jsonl"]?.hasMissingWorkspace == true)
        #expect(byFile["file-cwd.jsonl"]?.hasMissingWorkspace == true)
        #expect(byFile["no-cwd.jsonl"]?.hasMissingWorkspace == true)
    }

    @Test("Organizer hides missing-workspace saved rows by default while preserving drafts, pins, and active workers")
    func organizerHidesMissingWorkspacesByDefault() {
        let now = Date(timeIntervalSince1970: 1_776_268_800)
        let validRow = makeRow(
            filePath: "/sessions/valid.jsonl",
            title: "Valid",
            status: .saved,
            lastUpdated: now,
            hasMissingWorkspace: false
        )
        let missingSavedRow = makeRow(
            filePath: "/sessions/missing-saved.jsonl",
            title: "Missing Saved",
            status: .saved,
            lastUpdated: now.addingTimeInterval(-60),
            hasMissingWorkspace: true
        )
        let missingPinnedRow = makeRow(
            filePath: "/sessions/missing-pinned.jsonl",
            title: "Missing Pinned",
            isPinned: true,
            status: .saved,
            lastUpdated: now.addingTimeInterval(-120),
            hasMissingWorkspace: true
        )
        let missingActiveWorkerRow = makeRow(
            filePath: "/sessions/missing-active.jsonl",
            title: "Missing Active",
            status: .ready,
            lastUpdated: now.addingTimeInterval(-180),
            hasActiveWorker: true,
            hasMissingWorkspace: true
        )
        let draftRow = LibraryConversationRow(
            identity: .draft(SessionHandle()),
            title: "Local Draft",
            status: .draft,
            lastUpdated: now.addingTimeInterval(-240)
        )

        let rows = [validRow, missingSavedRow, missingPinnedRow, missingActiveWorkerRow, draftRow]

        let defaultSections = SessionLibraryOrganizer.organize(
            rows: rows,
            groupingMode: .day,
            searchOptions: LibrarySearchOptions(),
            now: now
        )
        let defaultTitles = defaultSections.flatMap(\.rows).map(\.title)
        #expect(defaultTitles == ["Missing Pinned", "Valid", "Missing Active", "Local Draft"])

        let revealedSections = SessionLibraryOrganizer.organize(
            rows: rows,
            groupingMode: .day,
            searchOptions: LibrarySearchOptions(includeMissingWorkspaces: true),
            now: now
        )
        let revealedTitles = revealedSections.flatMap(\.rows).map(\.title)
        #expect(revealedTitles == ["Missing Pinned", "Valid", "Missing Saved", "Missing Active", "Local Draft"])
    }

    @Test("Disambiguated workspace labels preserve unique basenames and expand collisions")
    func workspaceLabelDisambiguation() {
        let labels = LibraryConversationRow.disambiguatedWorkspaceLabels(for: [
            URL(fileURLWithPath: "/Users/dev/red-eye"),
            URL(fileURLWithPath: "/Users/dev/client/web"),
            URL(fileURLWithPath: "/Users/dev/server/web")
        ])

        #expect(labels[LibrarySessionIdentity.canonicalPath(for: URL(fileURLWithPath: "/Users/dev/red-eye"))] == "red-eye")
        #expect(labels[LibrarySessionIdentity.canonicalPath(for: URL(fileURLWithPath: "/Users/dev/client/web"))] == "client/web")
        #expect(labels[LibrarySessionIdentity.canonicalPath(for: URL(fileURLWithPath: "/Users/dev/server/web"))] == "server/web")
    }
}
