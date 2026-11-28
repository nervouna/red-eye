import Foundation

public enum DiagnosticCategory: String, Codable, Equatable, Hashable, Sendable {
    case command
    case response
    case event
    case extensionUI
    case framing
    case lifecycle
    case error
}

public struct DiagnosticEntry: Equatable, Hashable, Sendable {
    public let timestamp: Date
    public let workerGeneration: WorkerGeneration
    public let category: DiagnosticCategory
    public let recordType: String
    public let durationMs: Double?
    public let exitStatus: Int32?
    public let summary: String

    public init(
        timestamp: Date = Date(),
        workerGeneration: WorkerGeneration,
        category: DiagnosticCategory,
        recordType: String,
        durationMs: Double? = nil,
        exitStatus: Int32? = nil,
        summary: String
    ) {
        self.timestamp = timestamp
        self.workerGeneration = workerGeneration
        self.category = category
        self.recordType = recordType
        self.durationMs = durationMs
        self.exitStatus = exitStatus
        self.summary = DiagnosticsLog.sanitizeSummary(summary)
    }
}

public struct DiagnosticsLog: Sendable {
    public static let defaultCapacity = 256
    public static let maxSummaryLength = 240

    public let capacity: Int
    private var storage: [DiagnosticEntry] = []

    public init(capacity: Int = DiagnosticsLog.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public var entries: [DiagnosticEntry] {
        storage
    }

    public mutating func record(
        timestamp: Date = Date(),
        workerGeneration: WorkerGeneration,
        category: DiagnosticCategory,
        recordType: String,
        durationMs: Double? = nil,
        exitStatus: Int32? = nil,
        summary: String
    ) {
        let entry = DiagnosticEntry(
            timestamp: timestamp,
            workerGeneration: workerGeneration,
            category: category,
            recordType: recordType,
            durationMs: durationMs,
            exitStatus: exitStatus,
            summary: summary
        )
        if storage.count >= capacity {
            storage.removeFirst(storage.count - capacity + 1)
        }
        storage.append(entry)
    }

    public mutating func clear() {
        storage.removeAll(keepingCapacity: true)
    }

    public static func sanitizeSummary(_ raw: String) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if singleLine.count <= maxSummaryLength {
            return singleLine
        }
        let prefixCount = maxSummaryLength - 1
        return String(singleLine.prefix(prefixCount)) + "…"
    }
}
