import Foundation

public enum ActiveBranchExportError: Error, Equatable, Sendable {
    case sourceNotFound(URL)
    case destinationMatchesSource
    case exceedsExportLimit(fileSize: UInt64, maxBytes: UInt64, advice: String)
    case invalidJSONL(line: Int, reason: String)
    case missingSessionHeader
    case invalidSessionHeader(String)
    case leafNotFound(String)
    case brokenParentChain(missingParentId: String, childId: String)
    case cyclicParentChain(entryId: String)
}

public struct ActiveBranchExportResult: Sendable, Equatable {
    public let destinationURL: URL
    public let sessionId: String
    public let leafId: String?
    public let exportedEntryCount: Int
    public let totalSourceEntries: Int

    public init(
        destinationURL: URL,
        sessionId: String,
        leafId: String?,
        exportedEntryCount: Int,
        totalSourceEntries: Int
    ) {
        self.destinationURL = destinationURL
        self.sessionId = sessionId
        self.leafId = leafId
        self.exportedEntryCount = exportedEntryCount
        self.totalSourceEntries = totalSourceEntries
    }
}

public struct ActiveBranchJSONLExporter: Sendable {
    public static let defaultMaxFileBytes: UInt64 = 64 * 1024 * 1024

    public init() {}

    public func exportActiveBranch(
        from sourceURL: URL,
        to destinationURL: URL,
        leafId: String? = nil,
        maxFileBytes: UInt64 = defaultMaxFileBytes
    ) throws -> ActiveBranchExportResult {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: sourceURL.path) else {
            throw ActiveBranchExportError.sourceNotFound(sourceURL)
        }

        let canonicalSource = canonicalFileURL(for: sourceURL, fileManager: fileManager)
        let canonicalDestination = canonicalFileURL(for: destinationURL, fileManager: fileManager)
        if canonicalSource == canonicalDestination {
            throw ActiveBranchExportError.destinationMatchesSource
        }

        let attributes = try fileManager.attributesOfItem(atPath: sourceURL.path)
        let fileSize = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        if fileSize > maxFileBytes {
            throw ActiveBranchExportError.exceedsExportLimit(
                fileSize: fileSize,
                maxBytes: maxFileBytes,
                advice: "Session file exceeds export limit; use Terminal handoff to export or inspect."
            )
        }

        let data = try Data(contentsOf: sourceURL)
        guard let content = String(data: data, encoding: .utf8) else {
            throw ActiveBranchExportError.invalidJSONL(line: 1, reason: "File is not valid UTF-8.")
        }

        let decoder = JSONDecoder()
        var headerLine: String?
        var sessionId: String?
        var entriesById: [String: (rawLine: String, object: [String: JSONValue])] = [:]
        var latestEntryId: String?
        var totalSourceEntries = 0

        let rawLines = content.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, rawSlice) in rawLines.enumerated() {
            let lineNumber = index + 1
            let trimmedLine = rawSlice.hasSuffix("\r")
                ? String(rawSlice.dropLast())
                : String(rawSlice)
            if trimmedLine.trimmingCharacters(in: .whitespaces).isEmpty {
                continue
            }

            let decoded: JSONValue
            do {
                decoded = try decoder.decode(JSONValue.self, from: Data(trimmedLine.utf8))
            } catch {
                throw ActiveBranchExportError.invalidJSONL(
                    line: lineNumber,
                    reason: "Malformed JSON: \(error.localizedDescription)"
                )
            }

            guard case let .object(object) = decoded else {
                throw ActiveBranchExportError.invalidJSONL(
                    line: lineNumber,
                    reason: "JSONL line must be a JSON object."
                )
            }

            if headerLine == nil {
                guard object["type"]?.stringValue == "session" else {
                    throw ActiveBranchExportError.missingSessionHeader
                }
                guard let version = object["version"]?.intValue, version == 3 else {
                    throw ActiveBranchExportError.invalidSessionHeader(
                        "Session header must be V3."
                    )
                }
                guard let id = object["id"]?.stringValue, !id.isEmpty else {
                    throw ActiveBranchExportError.invalidSessionHeader(
                        "Session header must include a non-empty id."
                    )
                }
                headerLine = trimmedLine
                sessionId = id
                continue
            }

            guard let entryId = object["id"]?.stringValue, !entryId.isEmpty else {
                throw ActiveBranchExportError.invalidJSONL(
                    line: lineNumber,
                    reason: "Session entry is missing a non-empty id."
                )
            }
            guard let entryType = object["type"]?.stringValue, !entryType.isEmpty else {
                throw ActiveBranchExportError.invalidJSONL(
                    line: lineNumber,
                    reason: "Session entry is missing a non-empty type."
                )
            }

            totalSourceEntries += 1
            entriesById[entryId] = (trimmedLine, object)
            latestEntryId = entryId
        }

        guard let headerLine, let sessionId else {
            throw ActiveBranchExportError.missingSessionHeader
        }

        let targetLeafId = leafId ?? latestEntryId
        if let requestedLeaf = leafId, entriesById[requestedLeaf] == nil {
            throw ActiveBranchExportError.leafNotFound(requestedLeaf)
        }

        var orderedBranchLines: [String] = []
        if let targetLeafId {
            var visited = Set<String>()
            var currentId: String? = targetLeafId
            var childId = targetLeafId

            while let id = currentId {
                if visited.contains(id) {
                    throw ActiveBranchExportError.cyclicParentChain(entryId: id)
                }
                guard let entry = entriesById[id] else {
                    throw ActiveBranchExportError.brokenParentChain(
                        missingParentId: id,
                        childId: childId
                    )
                }
                visited.insert(id)
                orderedBranchLines.append(entry.rawLine)
                childId = id
                currentId = entry.object["parentId"]?.stringValue
            }

            orderedBranchLines.reverse()
        }

        let outputLines = [headerLine] + orderedBranchLines
        let outputString = outputLines.joined(separator: "\n") + "\n"
        let destinationDirectory = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        try Data(outputString.utf8).write(to: destinationURL, options: .atomic)

        return ActiveBranchExportResult(
            destinationURL: destinationURL,
            sessionId: sessionId,
            leafId: targetLeafId,
            exportedEntryCount: orderedBranchLines.count,
            totalSourceEntries: totalSourceEntries
        )
    }

    private func canonicalFileURL(for url: URL, fileManager: FileManager) -> URL {
        let standardized = url.standardizedFileURL
        if fileManager.fileExists(atPath: standardized.path) {
            return standardized.resolvingSymlinksInPath().standardizedFileURL
        }
        let parent = standardized.deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .standardizedFileURL
        return parent.appendingPathComponent(standardized.lastPathComponent, isDirectory: false)
            .standardizedFileURL
    }
}
