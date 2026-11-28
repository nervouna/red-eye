import Foundation

public struct SessionHandle: Sendable, Hashable, Identifiable {
    public let id: UUID

    public init(id: UUID = UUID()) {
        self.id = id
    }
}

public struct WorkerGeneration: Sendable, Hashable, Comparable {
    public let rawValue: UInt64

    public static let initial = WorkerGeneration(rawValue: 0)

    public init(rawValue: UInt64 = 0) {
        self.rawValue = rawValue
    }

    public mutating func increment() -> WorkerGeneration {
        let next = WorkerGeneration(rawValue: rawValue + 1)
        self = next
        return next
    }

    public func next() -> WorkerGeneration {
        WorkerGeneration(rawValue: rawValue + 1)
    }

    public static func < (lhs: WorkerGeneration, rhs: WorkerGeneration) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
