import Foundation

public enum LibrarySortOrder: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case recent
    case thread
    case relevance
}

public struct LibrarySearchOptions: Equatable, Sendable {
    public var query: String
    public var namedOnly: Bool
    public var currentDirectoryOnly: URL?
    public var sortOrder: LibrarySortOrder
    public var useRegex: Bool
    public var includeMissingWorkspaces: Bool

    public init(
        query: String = "",
        namedOnly: Bool = false,
        currentDirectoryOnly: URL? = nil,
        sortOrder: LibrarySortOrder = .recent,
        useRegex: Bool = false,
        includeMissingWorkspaces: Bool = false
    ) {
        self.query = query
        self.namedOnly = namedOnly
        self.currentDirectoryOnly = currentDirectoryOnly
        self.sortOrder = sortOrder
        self.useRegex = useRegex
        self.includeMissingWorkspaces = includeMissingWorkspaces
    }
}

public struct LibrarySection: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let rows: [LibraryConversationRow]
    public let isPinnedSection: Bool

    public init(
        id: String,
        title: String,
        rows: [LibraryConversationRow],
        isPinnedSection: Bool = false
    ) {
        self.id = id
        self.title = title
        self.rows = rows
        self.isPinnedSection = isPinnedSection
    }
}

public enum SessionLibraryOrganizer {
    private enum CompiledQuery {
        case empty
        case invalidRegex
        case regex(NSRegularExpression)
        case exactPhrase(String)
        case terms([String], fullQuery: String)
    }

    public static func organize(
        rows: [LibraryConversationRow],
        groupingMode: ConversationGroupingMode,
        searchOptions: LibrarySearchOptions = LibrarySearchOptions(),
        calendar: Calendar = .current,
        now: Date = Date(),
        contentMatches: Set<LibrarySessionIdentity> = []
    ) -> [LibrarySection] {
        let compiledQuery = compileQuery(searchOptions.query, useRegex: searchOptions.useRegex)
        if case .invalidRegex = compiledQuery {
            return []
        }

        let targetDirectoryPath = searchOptions.currentDirectoryOnly.map {
            LibrarySessionIdentity.canonicalPath(for: $0)
        }

        var scoredRows: [(row: LibraryConversationRow, score: Int)] = []
        scoredRows.reserveCapacity(rows.count)

        for row in rows {
            if !searchOptions.includeMissingWorkspaces && row.hasMissingWorkspace && !row.isPinned && !row.hasActiveWorker {
                continue
            }
            if searchOptions.namedOnly && !row.hasExplicitName {
                continue
            }
            if let targetDirectoryPath {
                guard let rowDir = row.workingDirectory,
                      LibrarySessionIdentity.canonicalPath(for: rowDir) == targetDirectoryPath else {
                    continue
                }
            }
            if let score = matchScore(for: row, query: compiledQuery) {
                scoredRows.append((row, score))
            } else if contentMatches.contains(row.identity) {
                scoredRows.append((row, 30))
            }
        }

        var sections: [LibrarySection] = []

        let pinnedRows = scoredRows
            .filter { $0.row.isPinned }
            .map(\.row)
            .sorted(by: compareByRecency)

        if !pinnedRows.isEmpty {
            sections.append(
                LibrarySection(
                    id: "pinned",
                    title: "Pinned",
                    rows: pinnedRows,
                    isPinnedSection: true
                )
            )
        }

        let ordinary = scoredRows.filter { !$0.row.isPinned }
        guard !ordinary.isEmpty else {
            return sections
        }

        switch groupingMode {
        case .day:
            sections.append(
                contentsOf: groupByDay(
                    ordinary,
                    sortOrder: searchOptions.sortOrder,
                    calendar: calendar,
                    now: now
                )
            )
        case .workingDirectory:
            sections.append(
                contentsOf: groupByWorkingDirectory(
                    ordinary,
                    sortOrder: searchOptions.sortOrder
                )
            )
        case .status:
            sections.append(
                contentsOf: groupByStatus(
                    ordinary,
                    sortOrder: searchOptions.sortOrder
                )
            )
        }

        return sections
    }

    private static func compileQuery(_ rawQuery: String, useRegex: Bool) -> CompiledQuery {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .empty
        }
        if useRegex {
            guard let regex = try? NSRegularExpression(
                pattern: trimmed,
                options: [.caseInsensitive]
            ) else {
                return .invalidRegex
            }
            return .regex(regex)
        }
        if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            let inner = String(trimmed.dropFirst().dropLast())
            if inner.isEmpty {
                return .empty
            }
            return .exactPhrase(inner)
        }
        let terms = trimmed
            .split(whereSeparator: \.isWhitespace)
            .map { String($0) }
        return .terms(terms, fullQuery: trimmed)
    }

    private static func matchScore(
        for row: LibraryConversationRow,
        query: CompiledQuery
    ) -> Int? {
        let title = row.title
        let path = row.workingDirectory?.path ?? ""
        let sessionId = row.sessionId ?? ""
        let fileName = row.sessionFile?.lastPathComponent ?? ""

        switch query {
        case .empty:
            return 0
        case .invalidRegex:
            return nil
        case let .regex(regex):
            let fields = [title, path, sessionId, fileName]
            for (index, field) in fields.enumerated() where !field.isEmpty {
                let range = NSRange(field.startIndex..<field.endIndex, in: field)
                if regex.firstMatch(in: field, options: [], range: range) != nil {
                    return 100 - index * 10
                }
            }
            return nil
        case let .exactPhrase(phrase):
            if title.localizedCaseInsensitiveContains(phrase) {
                return 120
            }
            if path.localizedCaseInsensitiveContains(phrase)
                || sessionId.localizedCaseInsensitiveContains(phrase)
                || fileName.localizedCaseInsensitiveContains(phrase) {
                return 70
            }
            return nil
        case let .terms(terms, fullQuery):
            if title.localizedCaseInsensitiveContains(fullQuery) {
                let isPrefix = title.lowercased().hasPrefix(fullQuery.lowercased())
                return isPrefix ? 140 : 120
            }
            let combined = [title, path, sessionId, fileName].joined(separator: "\n")
            guard terms.allSatisfy({ combined.localizedCaseInsensitiveContains($0) }) else {
                return nil
            }
            let allInTitle = terms.allSatisfy { title.localizedCaseInsensitiveContains($0) }
            return allInTitle ? 100 : 60
        }
    }

    private static func groupByDay(
        _ items: [(row: LibraryConversationRow, score: Int)],
        sortOrder: LibrarySortOrder,
        calendar: Calendar,
        now: Date
    ) -> [LibrarySection] {
        let todayStart = calendar.startOfDay(for: now)
        let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart)

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        formatter.dateStyle = .medium
        formatter.timeStyle = .none

        var buckets: [Date: [(row: LibraryConversationRow, score: Int)]] = [:]
        var undated: [(row: LibraryConversationRow, score: Int)] = []
        for item in items {
            guard item.row.lastUpdated != .distantPast else {
                undated.append(item)
                continue
            }
            let dayStart = calendar.startOfDay(for: item.row.lastUpdated)
            buckets[dayStart, default: []].append(item)
        }

        let sortedDays = buckets.keys.sorted(by: >)
        var sections = sortedDays.map { dayStart in
            let title: String
            let id: String
            if dayStart == todayStart {
                title = "Today"
                id = "day:today"
            } else if dayStart == yesterdayStart {
                title = "Yesterday"
                id = "day:yesterday"
            } else {
                title = formatter.string(from: dayStart)
                id = "day:\(Int(dayStart.timeIntervalSince1970))"
            }
            let rows = sortItems(buckets[dayStart] ?? [], sortOrder: sortOrder)
            return LibrarySection(id: id, title: title, rows: rows)
        }
        if !undated.isEmpty {
            sections.append(LibrarySection(id: "day:unknown", title: "Date Unknown", rows: sortItems(undated, sortOrder: sortOrder)))
        }
        return sections
    }

    private static func groupByWorkingDirectory(
        _ items: [(row: LibraryConversationRow, score: Int)],
        sortOrder: LibrarySortOrder
    ) -> [LibrarySection] {
        let directoryURLs = items.compactMap { $0.row.workingDirectory }
        let labelsByCanonicalPath = LibraryConversationRow.disambiguatedWorkspaceLabels(for: directoryURLs)

        struct GroupBucket {
            let id: String
            let title: String
            var items: [(row: LibraryConversationRow, score: Int)]
            var newestDate: Date
        }

        var buckets: [String: GroupBucket] = [:]

        for item in items {
            let key: String
            let title: String
            if let cwd = item.row.workingDirectory {
                let canonical = LibrarySessionIdentity.canonicalPath(for: cwd)
                key = "dir:\(canonical)"
                title = labelsByCanonicalPath[canonical] ?? cwd.lastPathComponent
            } else if item.row.status == .draft && !item.row.hasUnreadableMetadata {
                key = "dir:__no_workspace__"
                title = "No workspace yet"
            } else {
                key = "dir:__unknown_directory__"
                title = "Unknown directory"
            }

            if var existing = buckets[key] {
                existing.items.append(item)
                if item.row.lastUpdated > existing.newestDate {
                    existing.newestDate = item.row.lastUpdated
                }
                buckets[key] = existing
            } else {
                buckets[key] = GroupBucket(
                    id: key,
                    title: title,
                    items: [item],
                    newestDate: item.row.lastUpdated
                )
            }
        }

        let sortedBuckets = buckets.values.sorted { lhs, rhs in
            if lhs.newestDate != rhs.newestDate {
                return lhs.newestDate > rhs.newestDate
            }
            if lhs.title != rhs.title {
                return lhs.title < rhs.title
            }
            return lhs.id < rhs.id
        }

        return sortedBuckets.map { bucket in
            LibrarySection(
                id: bucket.id,
                title: bucket.title,
                rows: sortItems(bucket.items, sortOrder: sortOrder)
            )
        }
    }

    private static func groupByStatus(
        _ items: [(row: LibraryConversationRow, score: Int)],
        sortOrder: LibrarySortOrder
    ) -> [LibrarySection] {
        var buckets: [LibraryConversationStatus: [(row: LibraryConversationRow, score: Int)]] = [:]
        for item in items {
            buckets[item.row.status, default: []].append(item)
        }

        var sections: [LibrarySection] = []
        for status in LibraryConversationStatus.allCases {
            guard let groupItems = buckets[status], !groupItems.isEmpty else {
                continue
            }
            sections.append(
                LibrarySection(
                    id: "status:\(status.rawValue)",
                    title: status.displayName,
                    rows: sortItems(groupItems, sortOrder: sortOrder)
                )
            )
        }
        return sections
    }

    private static func sortItems(
        _ items: [(row: LibraryConversationRow, score: Int)],
        sortOrder: LibrarySortOrder
    ) -> [LibraryConversationRow] {
        items.sorted { lhs, rhs in
            switch sortOrder {
            case .recent:
                return compareByRecency(lhs.row, rhs.row)
            case .thread:
                if lhs.row.createdAt != rhs.row.createdAt {
                    return lhs.row.createdAt > rhs.row.createdAt
                }
                return compareByRecency(lhs.row, rhs.row)
            case .relevance:
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                return compareByRecency(lhs.row, rhs.row)
            }
        }
        .map(\.row)
    }

    private static func compareByRecency(
        _ lhs: LibraryConversationRow,
        _ rhs: LibraryConversationRow
    ) -> Bool {
        if lhs.lastUpdated != rhs.lastUpdated {
            return lhs.lastUpdated > rhs.lastUpdated
        }
        return lhs.identity < rhs.identity
    }
}

public struct ContentSearchMatch: Equatable, Sendable {
    public let identity: LibrarySessionIdentity
    public let fileURL: URL
    public let lineNumber: Int
    public let snippet: String

    public init(
        identity: LibrarySessionIdentity,
        fileURL: URL,
        lineNumber: Int,
        snippet: String
    ) {
        self.identity = identity
        self.fileURL = fileURL
        self.lineNumber = lineNumber
        self.snippet = snippet
    }
}

public struct ContentSearchResult: Equatable, Sendable {
    public let matches: [ContentSearchMatch]
    public let isComplete: Bool
    public let truncatedFiles: Int

    public init(
        matches: [ContentSearchMatch],
        isComplete: Bool,
        truncatedFiles: Int
    ) {
        self.matches = matches
        self.isComplete = isComplete
        self.truncatedFiles = truncatedFiles
    }
}

public struct SessionContentSearcher: Sendable {
    public let maxBytesPerFile: Int
    public let maxMatchesPerFile: Int
    public let maxTotalMatches: Int

    public init(
        maxBytesPerFile: Int = 512 * 1024,
        maxMatchesPerFile: Int = 10,
        maxTotalMatches: Int = 200
    ) {
        self.maxBytesPerFile = max(1, maxBytesPerFile)
        self.maxMatchesPerFile = max(1, maxMatchesPerFile)
        self.maxTotalMatches = max(1, maxTotalMatches)
    }

    public func search(
        rows: [LibraryConversationRow],
        query: String,
        useRegex: Bool = false
    ) async -> ContentSearchResult {
        if Task.isCancelled {
            return ContentSearchResult(matches: [], isComplete: false, truncatedFiles: 0)
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ContentSearchResult(matches: [], isComplete: true, truncatedFiles: 0)
        }

        let compiledRegex: NSRegularExpression?
        if useRegex {
            guard let regex = try? NSRegularExpression(pattern: trimmed, options: [.caseInsensitive]) else {
                return ContentSearchResult(matches: [], isComplete: true, truncatedFiles: 0)
            }
            compiledRegex = regex
        } else {
            compiledRegex = nil
        }

        let workerTask = Task.detached(priority: .utility) {
            if Task.isCancelled {
                return ContentSearchResult(matches: [], isComplete: false, truncatedFiles: 0)
            }

            var matches: [ContentSearchMatch] = []
            var truncatedFiles = 0
            var isComplete = true

            for row in rows {
                if Task.isCancelled {
                    isComplete = false
                    break
                }
                guard matches.count < maxTotalMatches else {
                    isComplete = false
                    break
                }
                guard let fileURL = row.sessionFile, !row.isMissingFile else {
                    continue
                }
                if Task.isCancelled {
                    isComplete = false
                    break
                }
                guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
                    isComplete = false
                    continue
                }

                let fileSize = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let fileRead = Result { try handle.read(upToCount: maxBytesPerFile) ?? Data() }
                try? handle.close()
                guard case let .success(data) = fileRead else {
                    isComplete = false
                    continue
                }

                if Task.isCancelled {
                    isComplete = false
                    break
                }

                var fileWasTruncated = fileSize > data.count
                let text = String(decoding: data, as: UTF8.self)
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                var fileMatches = 0

                for (index, lineSubstring) in lines.enumerated() {
                    if Task.isCancelled {
                        isComplete = false
                        break
                    }
                    let line = String(lineSubstring)
                    let matched: Bool
                    if let compiledRegex {
                        let range = NSRange(line.startIndex..<line.endIndex, in: line)
                        matched = compiledRegex.firstMatch(in: line, options: [], range: range) != nil
                    } else {
                        matched = line.localizedCaseInsensitiveContains(trimmed)
                    }

                    if matched {
                        let snippet = String(line.prefix(240))
                        matches.append(
                            ContentSearchMatch(
                                identity: row.identity,
                                fileURL: fileURL,
                                lineNumber: index + 1,
                                snippet: snippet
                            )
                        )
                        fileMatches += 1
                        if matches.count >= maxTotalMatches {
                            isComplete = false
                            break
                        }
                        if fileMatches >= maxMatchesPerFile {
                            fileWasTruncated = true
                            break
                        }
                    }
                }

                if Task.isCancelled {
                    isComplete = false
                    break
                }

                if fileWasTruncated {
                    truncatedFiles += 1
                    isComplete = false
                }
            }

            return ContentSearchResult(
                matches: matches,
                isComplete: isComplete,
                truncatedFiles: truncatedFiles
            )
        }

        return await withTaskCancellationHandler {
            await workerTask.value
        } onCancel: {
            workerTask.cancel()
        }
    }
}
