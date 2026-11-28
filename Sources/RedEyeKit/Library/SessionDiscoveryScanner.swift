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
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraRoots: [URL] = []
    ) -> [URL] {
        var primaryRoots: [URL] = []
        if let explicitSessionDir = environment["PI_CODING_AGENT_SESSION_DIR"],
           !explicitSessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            primaryRoots.append(URL(fileURLWithPath: explicitSessionDir, isDirectory: true))
        } else if let agentDir = environment["PI_CODING_AGENT_DIR"],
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
        batchSize: Int = SessionDiscoveryScanner.defaultBatchSize,
        maxHeaderBytes: Int = SessionDiscoveryScanner.defaultMaxHeaderBytes
    ) -> AsyncStream<DiscoveryBatchResult> {
        let effectiveBatchSize = max(1, batchSize)
        let effectiveMaxBytes = max(1024, maxHeaderBytes)
        let alreadyDiscovered = discoveredIdentities
        let alreadySeenPaths = discoveredCanonicalPaths

        return AsyncStream { continuation in
            let worker = Task.detached(priority: .utility) {
                let outcome = Self.collectCandidates(roots: roots)
                let unreadableRoots = outcome.unreadableRoots
                let pinnedPathSet = Set(
                    pinnedReferences.map {
                        LibrarySessionIdentity.canonicalPath(for: URL(fileURLWithPath: $0))
                    }
                )

                var batch: [LibraryConversationRow] = []
                batch.reserveCapacity(effectiveBatchSize)

                for candidate in outcome.candidates {
                    if Task.isCancelled {
                        return
                    }
                    if alreadyDiscovered.contains(candidate.identity) {
                        continue
                    }

                    let row = Self.parseSessionRow(
                        fileURL: candidate.fileURL,
                        identity: candidate.identity,
                        isPinned: pinnedPathSet.contains(candidate.canonicalFilePath),
                        maxHeaderBytes: effectiveMaxBytes
                    )
                    batch.append(row)

                    if batch.count >= effectiveBatchSize {
                        if Task.isCancelled {
                            return
                        }
                        let emitted = batch
                        batch.removeAll(keepingCapacity: true)
                        await self.recordEmitted(emitted)
                        continuation.yield(
                            DiscoveryBatchResult(
                                rows: emitted,
                                unreadableRoots: unreadableRoots,
                                isComplete: false
                            )
                        )
                    }
                }

                if Task.isCancelled {
                    return
                }

                var foundPaths = alreadySeenPaths
                for candidate in outcome.candidates {
                    foundPaths.insert(candidate.canonicalFilePath)
                }

                let fileManager = FileManager.default
                for pinnedReference in pinnedReferences {
                    if Task.isCancelled {
                        return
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

                if Task.isCancelled {
                    return
                }

                if !batch.isEmpty {
                    await self.recordEmitted(batch)
                }

                continuation.yield(
                    DiscoveryBatchResult(
                        rows: batch,
                        unreadableRoots: unreadableRoots,
                        isComplete: true
                    )
                )
                continuation.finish()
            }

            continuation.onTermination = { _ in
                worker.cancel()
            }
        }
    }

    private func recordEmitted(_ rows: [LibraryConversationRow]) {
        for row in rows {
            discoveredIdentities.insert(row.identity)
            if let path = row.identity.canonicalFilePath {
                discoveredCanonicalPaths.insert(path)
            }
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

    private static func collectCandidates(roots: [URL]) -> CandidateCollection {
        let fileManager = FileManager.default
        var candidates: [CandidateFile] = []
        var unreadableRoots: [URL] = []
        var seenFilePaths: Set<String> = []

        for root in roots {
            var isDirectory: ObjCBool = false
            let exists = fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory)
            guard exists, isDirectory.boolValue, fileManager.isReadableFile(atPath: root.path) else {
                unreadableRoots.append(root)
                continue
            }

            do {
                _ = try fileManager.contentsOfDirectory(atPath: root.path)
            } catch {
                unreadableRoots.append(root)
                continue
            }

            let canonicalRoot = LibrarySessionIdentity.canonicalPath(for: root)
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                unreadableRoots.append(root)
                continue
            }

            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension == "jsonl" else {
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
                        fileURL: fileURL,
                        identity: identity,
                        canonicalFilePath: canonicalFile
                    )
                )
            }
        }

        candidates.sort { $0.canonicalFilePath < $1.canonicalFilePath }
        return CandidateCollection(candidates: candidates, unreadableRoots: unreadableRoots)
    }

    private static func parseSessionRow(
        fileURL: URL,
        identity: LibrarySessionIdentity,
        isPinned: Bool,
        maxHeaderBytes: Int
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
                hasUnreadableMetadata: true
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
                hasUnreadableMetadata: true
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
            hasUnreadableMetadata: !sawSessionHeader || workingDirectory == nil
        )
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
