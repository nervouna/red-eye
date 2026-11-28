import Foundation

public struct AtPathMatch: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { relativePath }
    public let url: URL
    public let relativePath: String
    public let filename: String
    public let score: Int

    public init(url: URL, relativePath: String, filename: String, score: Int) {
        self.url = url
        self.relativePath = relativePath
        self.filename = filename
        self.score = score
    }
}

public struct AtQueryToken: Equatable, Hashable, Sendable {
    public let query: String
    public let range: Range<String.Index>

    public init(query: String, range: Range<String.Index>) {
        self.query = query
        self.range = range
    }
}

private final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

public struct AtPathSearcher: Sendable {
    public static let defaultIgnoredDirectories: Set<String> = [
        ".git",
        "node_modules",
        ".build",
        "DerivedData"
    ]
    public static let defaultMaxResults = 50
    public static let defaultMaxScannedFiles = 10_000

    public init() {}

    public func search(
        query: String,
        in workspaceURL: URL,
        maxResults: Int = defaultMaxResults,
        maxScannedFiles: Int = defaultMaxScannedFiles,
        ignoredDirectories: Set<String> = defaultIgnoredDirectories
    ) async throws -> [AtPathMatch] {
        let clampedMaxResults = max(1, maxResults)
        let clampedMaxScanned = max(1, maxScannedFiles)
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cancellationFlag = CancellationFlag()

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try Self.performSearch(
                query: normalizedQuery,
                workspaceURL: workspaceURL,
                maxResults: clampedMaxResults,
                maxScannedFiles: clampedMaxScanned,
                ignoredDirectories: ignoredDirectories,
                cancellationFlag: cancellationFlag
            )
        } onCancel: {
            cancellationFlag.cancel()
        }
    }

    public static func extractToken(in text: String, cursorIndex: String.Index) -> AtQueryToken? {
        guard cursorIndex <= text.endIndex else { return nil }
        var scan = cursorIndex
        while scan > text.startIndex {
            let prev = text.index(before: scan)
            let ch = text[prev]
            if ch.isWhitespace || ch.isNewline {
                return nil
            }
            if ch == "@" {
                if prev > text.startIndex {
                    let beforeAt = text[text.index(before: prev)]
                    if beforeAt.isLetter || beforeAt.isNumber || beforeAt == "_" {
                        return nil
                    }
                }
                let afterAt = text.index(after: prev)
                return AtQueryToken(
                    query: String(text[afterAt..<cursorIndex]),
                    range: prev..<cursorIndex
                )
            }
            scan = prev
        }
        return nil
    }

    public static func applyPathReferenceReplacement(
        in text: String,
        token: AtQueryToken,
        relativePath: String
    ) -> (text: String, nextCursorIndex: String.Index) {
        var updated = text
        let replacement = "@\(relativePath) "
        updated.replaceSubrange(token.range, with: replacement)
        let nextIndex = updated.index(token.range.lowerBound, offsetBy: replacement.count)
        return (updated, nextIndex)
    }

    public static func consumeTokenForAttachment(
        in text: String,
        token: AtQueryToken
    ) -> (text: String, nextCursorIndex: String.Index) {
        var updated = text
        let cursorOffset = updated.distance(from: updated.startIndex, to: token.range.lowerBound)
        updated.removeSubrange(token.range)
        let clampedOffset = min(cursorOffset, updated.count)
        let nextIndex = updated.index(updated.startIndex, offsetBy: clampedOffset)
        return (updated, nextIndex)
    }

    private static func performSearch(
        query: String,
        workspaceURL: URL,
        maxResults: Int,
        maxScannedFiles: Int,
        ignoredDirectories: Set<String>,
        cancellationFlag: CancellationFlag
    ) throws -> [AtPathMatch] {
        let resolvedRoot = workspaceURL.standardizedFileURL.resolvingSymlinksInPath()
        let rootComponents = resolvedRoot.pathComponents
        guard let enumerator = FileManager.default.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }

        var scannedFiles = 0
        var matches: [AtPathMatch] = []

        while let item = enumerator.nextObject() as? URL {
            if cancellationFlag.isCancelled || Task.isCancelled {
                throw CancellationError()
            }

            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isDirectory == true {
                if ignoredDirectories.contains(item.lastPathComponent) {
                    enumerator.skipDescendants()
                }
                continue
            }

            guard values?.isRegularFile == true else { continue }

            scannedFiles += 1
            if scannedFiles > maxScannedFiles {
                break
            }

            let resolvedItem = item.standardizedFileURL.resolvingSymlinksInPath()
            let itemComponents = resolvedItem.pathComponents
            guard itemComponents.count > rootComponents.count else { continue }
            let relativePath = itemComponents.dropFirst(rootComponents.count).joined(separator: "/")
            let filename = resolvedItem.lastPathComponent

            if query.isEmpty {
                matches.append(AtPathMatch(url: item, relativePath: relativePath, filename: filename, score: 0))
            } else if let score = scoreMatch(query: query, relativePath: relativePath, filename: filename) {
                matches.append(AtPathMatch(url: item, relativePath: relativePath, filename: filename, score: score))
            }
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if lhs.relativePath.count != rhs.relativePath.count {
                return lhs.relativePath.count < rhs.relativePath.count
            }
            return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
        }

        if matches.count > maxResults {
            return Array(matches.prefix(maxResults))
        }
        return matches
    }

    private static func scoreMatch(query: String, relativePath: String, filename: String) -> Int? {
        let lowerQuery = query.lowercased()
        let lowerName = filename.lowercased()
        let lowerPath = relativePath.lowercased()

        if lowerName == lowerQuery {
            return 1_000
        }
        if lowerName.hasPrefix(lowerQuery) {
            return 850
        }
        if lowerPath.hasPrefix(lowerQuery) {
            return 750
        }
        if lowerName.contains(lowerQuery) {
            return 600
        }
        if lowerPath.contains(lowerQuery) {
            return 450
        }
        if let fuzzyNameScore = fuzzySubsequenceScore(query: lowerQuery, target: lowerName) {
            return 300 + fuzzyNameScore
        }
        if let fuzzyPathScore = fuzzySubsequenceScore(query: lowerQuery, target: lowerPath) {
            return 150 + fuzzyPathScore
        }
        return nil
    }

    private static func fuzzySubsequenceScore(query: String, target: String) -> Int? {
        guard !query.isEmpty else { return 0 }
        var queryIndex = query.startIndex
        var targetIndex = target.startIndex
        var consecutive = 0
        var bonus = 0

        while queryIndex < query.endIndex && targetIndex < target.endIndex {
            if query[queryIndex] == target[targetIndex] {
                consecutive += 1
                bonus += consecutive * 4
                queryIndex = query.index(after: queryIndex)
            } else {
                consecutive = 0
            }
            targetIndex = target.index(after: targetIndex)
        }

        return queryIndex == query.endIndex ? bonus : nil
    }
}
