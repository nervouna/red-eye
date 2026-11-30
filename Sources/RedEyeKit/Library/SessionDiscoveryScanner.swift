import Foundation

public struct DiscoveryBatchResult: Equatable, Sendable {
    public let rows: [LibraryConversationRow]
    public let unreadableRoots: [URL]
    public let isComplete: Bool

    public init(
        rows: [LibraryConversationRow],
        unreadableRoots: [URL],
        isComplete: Bool
    ) {
        self.rows = rows
        self.unreadableRoots = unreadableRoots
        self.isComplete = isComplete
    }
}

public actor SessionDiscoveryScanner {
    public static let defaultBatchSize = 32
    public static let defaultMaxHeaderBytes = 65_536

    private var discoveredIdentities: Set<LibrarySessionIdentity> = []
    private var discoveredCanonicalPaths: Set<String> = []

    public init() {}

    public func reset() {
        discoveredIdentities.removeAll()
        discoveredCanonicalPaths.removeAll()
    }

    public static func defaultSessionRoots(
        environment: [String: String]? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraRoots: [URL] = []
    ) -> [URL] {
        var primaryRoots: [URL] = []
        if let explicitSessionDir = PiSettingsStore.environmentValue(forKey: "PI_CODING_AGENT_SESSION_DIR", override: environment),
           !explicitSessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            primaryRoots.append(URL(fileURLWithPath: explicitSessionDir, isDirectory: true))
        } else if let agentDir = PiSettingsStore.environmentValue(forKey: "PI_CODING_AGENT_DIR", override: environment),
                  !agentDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: agentDir, isDirectory: true)
                .appendingPathComponent("sessions", isDirectory: true)
            primaryRoots.append(url)
        } else {
            let defaultURL = homeDirectory
                .appendingPathComponent(".pi", isDirectory: true)
                .appendingPathComponent("agent", isDirectory: true)
                .appendingPathComponent("sessions", isDirectory: true)
            primaryRoots.append(defaultURL)
        }

        var seenPaths: Set<String> = []
        var deduplicated: [URL] = []
        for root in primaryRoots + extraRoots {
            let canonical = LibrarySessionIdentity.canonicalPath(for: root)
            if seenPaths.insert(canonical).inserted {
                deduplicated.append(root)
            }
        }
        return deduplicated
    }

    public func discover(
        roots: [URL],
        pinnedReferences: [String] = [],
        recentReferences: [String] = [],
        knownPaths: Set<String> = [],
        batchSize: Int = SessionDiscoveryScanner.defaultBatchSize,
        maxHeaderBytes: Int = SessionDiscoveryScanner.defaultMaxHeaderBytes
    ) -> AsyncStream<DiscoveryBatchResult> {
        let cursor = DiscoveryStreamCursor(
            scanner: self,
            roots: roots,
            pinnedReferences: pinnedReferences,
            recentReferences: recentReferences,
            effectiveBatchSize: max(1, batchSize),
            effectiveMaxBytes: max(1024, maxHeaderBytes),
            alreadyDiscovered: discoveredIdentities,
            alreadySeenPaths: discoveredCanonicalPaths.union(knownPaths)
        )

        return AsyncStream {
            await cursor.nextBatch()
        }
    }

    private func recordEmittedIfNotCancelled(_ rows: [LibraryConversationRow]) -> Bool {
        if Task.isCancelled {
            return false
        }
        for row in rows {
            discoveredIdentities.insert(row.identity)
            if let path = row.identity.canonicalFilePath {
                discoveredCanonicalPaths.insert(path)
            }
        }
        return true
    }

    private actor DiscoveryStreamCursor {
        private let scanner: SessionDiscoveryScanner
        private let roots: [URL]
        private let pinnedReferences: [String]
        private let recentReferences: [String]
        private let pinnedPathSet: Set<String>
        private let effectiveBatchSize: Int
        private let effectiveMaxBytes: Int
        private let alreadyDiscovered: Set<LibrarySessionIdentity>
        private let alreadySeenPaths: Set<String>

        private var candidates: [CandidateFile]?
        private var unreadableRoots: [URL] = []
        private var candidateIndex = 0
        private var missingPinnedURLs: [URL]?
        private var missingPinIndex = 0
        private var directoryExistsCache: [String: Bool] = [:]
        private var isFinished = false

        init(
            scanner: SessionDiscoveryScanner,
            roots: [URL],
            pinnedReferences: [String],
            recentReferences: [String],
            effectiveBatchSize: Int,
            effectiveMaxBytes: Int,
            alreadyDiscovered: Set<LibrarySessionIdentity>,
            alreadySeenPaths: Set<String>
        ) {
            self.scanner = scanner
            self.roots = roots
            self.pinnedReferences = pinnedReferences
            self.recentReferences = recentReferences
            self.pinnedPathSet = Set(
                pinnedReferences.map {
                    LibrarySessionIdentity.canonicalPath(for: URL(fileURLWithPath: $0))
                }
            )
            self.effectiveBatchSize = effectiveBatchSize
            self.effectiveMaxBytes = effectiveMaxBytes
            self.alreadyDiscovered = alreadyDiscovered
            self.alreadySeenPaths = alreadySeenPaths
        }

        func nextBatch() async -> DiscoveryBatchResult? {
            if isFinished || Task.isCancelled {
                return nil
            }

            if candidates == nil {
                let rootsToScan = roots
                let references = pinnedReferences + recentReferences
                let scanTask = Task.detached(priority: .utility) {
                    SessionDiscoveryScanner.collectCandidates(roots: rootsToScan, references: references)
                }
                let outcome = await withTaskCancellationHandler {
                    await scanTask.value
                } onCancel: {
                    scanTask.cancel()
                }
                if Task.isCancelled {
                    return nil
                }
                candidates = outcome.candidates
                unreadableRoots = outcome.unreadableRoots
            }

            guard let candidates else {
                return nil
            }

            var batch: [LibraryConversationRow] = []
            batch.reserveCapacity(effectiveBatchSize)

            var batchCandidates: [(candidate: CandidateFile, isPinned: Bool)] = []
            batchCandidates.reserveCapacity(effectiveBatchSize)
            while candidateIndex < candidates.count, batchCandidates.count < effectiveBatchSize {
                if Task.isCancelled {
                    return nil
                }
                let candidate = candidates[candidateIndex]
                candidateIndex += 1
                if alreadyDiscovered.contains(candidate.identity) || alreadySeenPaths.contains(candidate.canonicalFilePath) {
                    continue
                }
                batchCandidates.append((candidate, pinnedPathSet.contains(candidate.canonicalFilePath)))
            }

            if !batchCandidates.isEmpty {
                let maxBytes = effectiveMaxBytes
                let initialCache = directoryExistsCache
                let parseTask = Task.detached(priority: .utility) {
                    var cache = initialCache
                    var parsed: [LibraryConversationRow] = []
                    parsed.reserveCapacity(batchCandidates.count)
                    for entry in batchCandidates {
                        if Task.isCancelled {
                            break
                        }
                        parsed.append(
                            SessionDiscoveryScanner.parseSessionRow(
                                fileURL: entry.candidate.fileURL,
                                identity: entry.candidate.identity,
                                isPinned: entry.isPinned,
                                maxHeaderBytes: maxBytes,
                                directoryExistsCache: &cache
                            )
                        )
                    }
                    return (parsed, cache)
                }
                let (parsedRows, updatedCache) = await withTaskCancellationHandler {
                    await parseTask.value
                } onCancel: {
                    parseTask.cancel()
                }
                if Task.isCancelled {
                    return nil
                }
                directoryExistsCache = updatedCache
                batch.append(contentsOf: parsedRows)
            }

            if batch.count >= effectiveBatchSize {
                let recorded = await scanner.recordEmittedIfNotCancelled(batch)
                guard recorded else {
                    return nil
                }
                return DiscoveryBatchResult(
                    rows: batch,
                    unreadableRoots: unreadableRoots,
                    isComplete: false
                )
            }

            if missingPinnedURLs == nil {
                var foundPaths = alreadySeenPaths
                for candidate in candidates {
                    foundPaths.insert(candidate.canonicalFilePath)
                }
                let fileManager = FileManager.default
                var missing: [URL] = []
                for pinnedReference in pinnedReferences {
                    if Task.isCancelled {
                        return nil
                    }
                    let pinnedURL = URL(fileURLWithPath: pinnedReference)
                    let canonical = LibrarySessionIdentity.canonicalPath(for: pinnedURL)
                    guard !foundPaths.contains(canonical) else {
                        continue
                    }
                    guard !fileManager.fileExists(atPath: pinnedURL.path) else {
                        continue
                    }
                    let rootPath = LibrarySessionIdentity.canonicalPath(
                        for: pinnedURL.deletingLastPathComponent()
                    )
                    let identity = LibrarySessionIdentity.saved(
                        profileRoot: rootPath,
                        canonicalFilePath: canonical
                    )
                    if alreadyDiscovered.contains(identity) {
                        continue
                    }
                    missing.append(pinnedURL)
                }
                missingPinnedURLs = missing
            }

            if let missingPinnedURLs {
                while missingPinIndex < missingPinnedURLs.count, batch.count < effectiveBatchSize {
                    if Task.isCancelled {
                        return nil
                    }
                    let pinnedURL = missingPinnedURLs[missingPinIndex]
                    missingPinIndex += 1
                    let canonical = LibrarySessionIdentity.canonicalPath(for: pinnedURL)
                    let rootPath = LibrarySessionIdentity.canonicalPath(
                        for: pinnedURL.deletingLastPathComponent()
                    )
                    let identity = LibrarySessionIdentity.saved(
                        profileRoot: rootPath,
                        canonicalFilePath: canonical
                    )
                    let missingRow = LibraryConversationRow(
                        identity: identity,
                        sessionId: nil,
                        sessionFile: pinnedURL,
                        workingDirectory: nil,
                        title: pinnedURL.lastPathComponent,
                        hasExplicitName: false,
                        isEphemeral: false,
                        isMissingFile: true,
                        isPinned: true,
                        status: .saved,
                        lastUpdated: Date.distantPast,
                        createdAt: Date.distantPast,
                        hasActiveWorker: false,
                        hasUnreadableMetadata: true
                    )
                    batch.append(missingRow)
                }

                if batch.count >= effectiveBatchSize && missingPinIndex < missingPinnedURLs.count {
                    let recorded = await scanner.recordEmittedIfNotCancelled(batch)
                    guard recorded else {
                        return nil
                    }
                    return DiscoveryBatchResult(
                        rows: batch,
                        unreadableRoots: unreadableRoots,
                        isComplete: false
                    )
                }
            }

            if Task.isCancelled {
                return nil
            }

            if !batch.isEmpty {
                let recorded = await scanner.recordEmittedIfNotCancelled(batch)
                guard recorded else {
                    return nil
                }
            }

            isFinished = true
            return DiscoveryBatchResult(
                rows: batch,
                unreadableRoots: unreadableRoots,
                isComplete: true
            )
        }
    }

    private struct CandidateFile: Sendable {
        let fileURL: URL
        let identity: LibrarySessionIdentity
        let canonicalFilePath: String
    }

    private struct CandidateCollection: Sendable {
        let candidates: [CandidateFile]
        let unreadableRoots: [URL]
    }

    private static func collectCandidates(roots: [URL], references: [String]) -> CandidateCollection {
        let fileManager = FileManager.default
        var candidates: [CandidateFile] = []
        var unreadableRoots: [URL] = []
        var seenUnreadablePaths: Set<String> = []
        var seenFilePaths: Set<String> = []

        func recordUnreadable(_ url: URL) {
            let canonical = LibrarySessionIdentity.canonicalPath(for: url)
            if seenUnreadablePaths.insert(canonical).inserted {
                unreadableRoots.append(url)
            }
        }

        let rootPaths = roots.map { LibrarySessionIdentity.canonicalPath(for: $0) }
        for reference in references where reference.hasPrefix("/") {
            if Task.isCancelled { break }
            let url = URL(fileURLWithPath: reference)
            let path = LibrarySessionIdentity.canonicalPath(for: url)
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  seenFilePaths.insert(path).inserted else { continue }
            let root = rootPaths.first { path.hasPrefix($0 + "/") }
                ?? URL(fileURLWithPath: path).deletingLastPathComponent().path
            candidates.append(CandidateFile(fileURL: URL(fileURLWithPath: path),
                                            identity: .saved(profileRoot: root, canonicalFilePath: path),
                                            canonicalFilePath: path))
        }

        for root in roots {
            if Task.isCancelled {
                return CandidateCollection(candidates: [], unreadableRoots: unreadableRoots)
            }

            var isDirectory: ObjCBool = false
            let exists = fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory)
            guard exists, isDirectory.boolValue, fileManager.isReadableFile(atPath: root.path) else {
                recordUnreadable(root)
                continue
            }

            do {
                _ = try fileManager.contentsOfDirectory(atPath: root.path)
            } catch {
                recordUnreadable(root)
                continue
            }

            let canonicalRoot = LibrarySessionIdentity.canonicalPath(for: root)
            var enumerationErrors: [URL] = []
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles],
                errorHandler: { url, _ in
                    enumerationErrors.append(url)
                    return true
                }
            ) else {
                recordUnreadable(root)
                continue
            }

            for case let fileURL as URL in enumerator {
                if Task.isCancelled {
                    for errorURL in enumerationErrors {
                        recordUnreadable(errorURL)
                    }
                    return CandidateCollection(candidates: [], unreadableRoots: unreadableRoots)
                }

                guard fileURL.pathExtension == "jsonl" else {
                    continue
                }
                let resourceValues = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
                guard resourceValues?.isRegularFile == true else {
                    continue
                }

                let canonicalFile = LibrarySessionIdentity.canonicalPath(for: fileURL)
                guard seenFilePaths.insert(canonicalFile).inserted else {
                    continue
                }
                let identity = LibrarySessionIdentity.saved(
                    profileRoot: canonicalRoot,
                    canonicalFilePath: canonicalFile
                )
                candidates.append(
                    CandidateFile(
                        fileURL: URL(fileURLWithPath: canonicalFile),
                        identity: identity,
                        canonicalFilePath: canonicalFile
                    )
                )
            }

            for errorURL in enumerationErrors {
                recordUnreadable(errorURL)
            }
        }

        if Task.isCancelled {
            return CandidateCollection(candidates: [], unreadableRoots: unreadableRoots)
        }

        candidates.sort { $0.canonicalFilePath < $1.canonicalFilePath }
        return CandidateCollection(candidates: candidates, unreadableRoots: unreadableRoots)
    }

    private static func parseSessionRow(
        fileURL: URL,
        identity: LibrarySessionIdentity,
        isPinned: Bool,
        maxHeaderBytes: Int,
        directoryExistsCache: inout [String: Bool]
    ) -> LibraryConversationRow {
        let resourceValues = try? fileURL.resourceValues(
            forKeys: [.contentModificationDateKey, .creationDateKey, .fileSizeKey]
        )
        let modificationDate = resourceValues?.contentModificationDate
        let fileCreationDate = resourceValues?.creationDate
        let fileSize = resourceValues?.fileSize ?? 0

        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            let fallbackDate = modificationDate ?? fileCreationDate ?? Date.distantPast
            return LibraryConversationRow(
                identity: identity,
                sessionFile: fileURL,
                title: fileURL.lastPathComponent,
                isPinned: isPinned,
                status: .saved,
                lastUpdated: fallbackDate,
                createdAt: fileCreationDate ?? fallbackDate,
                hasUnreadableMetadata: true,
                hasMissingWorkspace: true
            )
        }
        defer { try? handle.close() }

        let data: Data
        do {
            data = try handle.read(upToCount: maxHeaderBytes) ?? Data()
        } catch {
            let fallbackDate = modificationDate ?? fileCreationDate ?? Date.distantPast
            return LibraryConversationRow(
                identity: identity,
                sessionFile: fileURL,
                title: fileURL.lastPathComponent,
                isPinned: isPinned,
                status: .saved,
                lastUpdated: fallbackDate,
                createdAt: fileCreationDate ?? fallbackDate,
                hasUnreadableMetadata: true,
                hasMissingWorkspace: true
            )
        }

        let isTruncated = fileSize > data.count && data.last != 0x0A
        var rawText = String(decoding: data, as: UTF8.self)
        if isTruncated, let lastNewline = rawText.lastIndex(of: "\n") {
            rawText = String(rawText[..<lastNewline])
        }

        var sessionId: String?
        var workingDirectory: URL?
        var headerCreatedAt: Date?
        var explicitName: String?
        var firstUserLine: String?
        var sawSessionHeader = false

        for substring in rawText.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let lineData = substring.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let type = object["type"] as? String else {
                continue
            }

            switch type {
            case "session":
                sawSessionHeader = true
                if let id = object["id"] as? String, !id.isEmpty {
                    sessionId = id
                }
                if let cwd = object["cwd"] as? String, !cwd.isEmpty {
                    workingDirectory = URL(fileURLWithPath: cwd, isDirectory: true)
                }
                if let timestamp = object["timestamp"] as? String {
                    headerCreatedAt = parseISO8601Date(timestamp)
                }
            case "session_info":
                if let name = object["name"] as? String {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    explicitName = trimmed.isEmpty ? nil : trimmed
                }
            case "message":
                if firstUserLine == nil,
                   let message = object["message"] as? [String: Any],
                   let role = message["role"] as? String,
                   role == "user" {
                    firstUserLine = extractUserText(from: message["content"])
                }
            default:
                break
            }
        }

        let createdAt = headerCreatedAt ?? fileCreationDate ?? modificationDate ?? Date.distantPast
        let lastUpdated = modificationDate ?? headerCreatedAt ?? fileCreationDate ?? Date.distantPast
        let resolved = LibraryConversationRow.resolvedTitle(
            explicitName: explicitName,
            firstUserLine: firstUserLine,
            sessionId: sessionId,
            isDraft: false
        )

        let hasMissingWorkspace = workingDirectory.map {
            !directoryExists(at: $0, cache: &directoryExistsCache)
        } ?? true

        return LibraryConversationRow(
            identity: identity,
            sessionId: sessionId,
            sessionFile: fileURL,
            workingDirectory: workingDirectory,
            title: sawSessionHeader ? resolved.title : fileURL.lastPathComponent,
            hasExplicitName: sawSessionHeader ? resolved.hasExplicitName : false,
            isEphemeral: false,
            isMissingFile: false,
            isPinned: isPinned,
            status: .saved,
            lastUpdated: lastUpdated,
            createdAt: createdAt,
            hasActiveWorker: false,
            hasUnreadableMetadata: !sawSessionHeader || workingDirectory == nil,
            hasMissingWorkspace: hasMissingWorkspace
        )
    }

    private static func directoryExists(at url: URL, cache: inout [String: Bool]) -> Bool {
        let key = url.standardizedFileURL.path
        if let cached = cache[key] {
            return cached
        }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: key, isDirectory: &isDirectory) && isDirectory.boolValue
        cache[key] = exists
        return exists
    }

    private static func extractUserText(from content: Any?) -> String? {
        if let text = content as? String {
            return text
        }
        if let blocks = content as? [[String: Any]] {
            for block in blocks {
                if let type = block["type"] as? String,
                   type == "text",
                   let text = block["text"] as? String,
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return text
                }
            }
        }
        return nil
    }

    private static func parseISO8601Date(_ string: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: string) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: string)
    }
}
