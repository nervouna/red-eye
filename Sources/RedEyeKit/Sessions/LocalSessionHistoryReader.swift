import Foundation

public struct LocalSessionHistoryResult: Equatable, Sendable {
    public let sessionId: String?
    public let sessionName: String?
    public let workingDirectory: URL?
    public let entriesById: [String: JSONValue]
    public let lastEntryId: String?
    public let leafId: String?
    public let truncated: Bool

    public init(
        sessionId: String? = nil,
        sessionName: String? = nil,
        workingDirectory: URL? = nil,
        entriesById: [String: JSONValue] = [:],
        lastEntryId: String? = nil,
        leafId: String? = nil,
        truncated: Bool = false
    ) {
        self.sessionId = sessionId
        self.sessionName = sessionName
        self.workingDirectory = workingDirectory
        self.entriesById = entriesById
        self.lastEntryId = lastEntryId
        self.leafId = leafId
        self.truncated = truncated
    }
}

public enum LocalSessionHistoryReader {
    public static let defaultMaxTotalBytes = 128 * 1024 * 1024
    public static let defaultMaxEntries = 50_000
    public static let defaultChunkSize = 64 * 1024

    nonisolated public static func read(
        from fileURL: URL,
        preferredLeafId: String? = nil,
        maxLineBytes: Int = JSONLFramer.defaultMaxRecordBytes,
        maxTotalBytes: Int = LocalSessionHistoryReader.defaultMaxTotalBytes,
        maxEntries: Int = LocalSessionHistoryReader.defaultMaxEntries,
        chunkSize: Int = LocalSessionHistoryReader.defaultChunkSize
    ) async throws -> LocalSessionHistoryResult {
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) {
            try readSynchronously(
                from: fileURL,
                preferredLeafId: preferredLeafId,
                maxLineBytes: maxLineBytes,
                maxTotalBytes: maxTotalBytes,
                maxEntries: maxEntries,
                chunkSize: chunkSize
            )
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    nonisolated private static func readSynchronously(
        from fileURL: URL,
        preferredLeafId: String?,
        maxLineBytes: Int,
        maxTotalBytes: Int,
        maxEntries: Int,
        chunkSize: Int
    ) throws -> LocalSessionHistoryResult {
        try Task.checkCancellation()

        let normalizedMaxTotalBytes = max(1, maxTotalBytes)
        let normalizedMaxEntries = max(1, maxEntries)
        let normalizedChunkSize = max(1, chunkSize)

        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var framer = JSONLFramer(maxRecordBytes: maxLineBytes)
        let decoder = JSONDecoder()

        var totalBytesRead = 0
        var entriesById: [String: JSONValue] = [:]
        var lastEntryId: String?
        var sessionId: String?
        var sessionName: String?
        var workingDirectory: URL?
        var truncated = false
        var lineIndex = 0
        var stoppedEarly = false

        func process(_ records: [Result<String, JSONLFramerError>]) -> Bool {
            for record in records {
                switch record {
                case .failure(.recordTooLarge), .failure(.invalidUTF8):
                    truncated = true
                    lineIndex += 1
                case let .success(line):
                    let currentIndex = lineIndex
                    lineIndex += 1
                    guard let data = line.data(using: .utf8),
                          let json = try? decoder.decode(JSONValue.self, from: data),
                          let object = json.objectValue else {
                        truncated = true
                        continue
                    }

                    let type = object["type"]?.stringValue
                    if currentIndex == 0 && type == "session" {
                        sessionId = object["id"]?.stringValue
                        if let cwd = object["cwd"]?.stringValue, cwd.hasPrefix("/") {
                            workingDirectory = URL(fileURLWithPath: cwd, isDirectory: true)
                                .resolvingSymlinksInPath()
                                .standardizedFileURL
                        }
                        continue
                    }

                    guard let id = object["id"]?.stringValue, !id.isEmpty, type != nil else {
                        truncated = true
                        continue
                    }

                    if type == "session_info", let name = object["name"]?.stringValue {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        sessionName = trimmed.isEmpty ? nil : trimmed
                    }

                    if entriesById.count >= normalizedMaxEntries && entriesById[id] == nil {
                        truncated = true
                        stoppedEarly = true
                        return false
                    }

                    entriesById[id] = json
                    lastEntryId = id
                }
            }
            return true
        }

        while true {
            try Task.checkCancellation()
            let remainingBytes = normalizedMaxTotalBytes - totalBytesRead
            if remainingBytes <= 0 {
                if let extra = try handle.read(upToCount: 1), !extra.isEmpty {
                    truncated = true
                    stoppedEarly = true
                }
                break
            }

            let readCount = min(normalizedChunkSize, remainingBytes)
            guard let chunk = try handle.read(upToCount: readCount), !chunk.isEmpty else {
                break
            }

            totalBytesRead += chunk.count
            let records = framer.append(chunk)
            if !process(records) {
                break
            }
        }

        if !stoppedEarly {
            try Task.checkCancellation()
            _ = process(framer.finish())
        }

        let resolvedLeafId: String?
        if let preferredLeafId, entriesById[preferredLeafId] != nil {
            resolvedLeafId = preferredLeafId
        } else {
            resolvedLeafId = lastEntryId
        }

        return LocalSessionHistoryResult(
            sessionId: sessionId,
            sessionName: sessionName,
            workingDirectory: workingDirectory,
            entriesById: entriesById,
            lastEntryId: lastEntryId,
            leafId: resolvedLeafId,
            truncated: truncated
        )
    }
}
