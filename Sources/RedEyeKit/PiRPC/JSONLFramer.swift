import Foundation

public enum JSONLFramerError: Error, Sendable, Equatable {
    case recordTooLarge(byteCount: Int, limit: Int)
    case invalidUTF8
}

public struct JSONLFramer: Sendable {
    public static let defaultMaxRecordBytes = 16 * 1024 * 1024

    public let maxRecordBytes: Int
    private var buffer = Data()
    private var isDrainingOversize = false
    private var oversizeByteCount = 0

    public init(maxRecordBytes: Int = JSONLFramer.defaultMaxRecordBytes) {
        self.maxRecordBytes = max(1, maxRecordBytes)
    }

    public mutating func append(_ chunk: Data) -> [Result<String, JSONLFramerError>] {
        guard !chunk.isEmpty else { return [] }

        var results: [Result<String, JSONLFramerError>] = []
        var scanIndex = chunk.startIndex

        while scanIndex < chunk.endIndex {
            let lfIndex = chunk[scanIndex...].firstIndex(of: 0x0A)

            if isDrainingOversize {
                if let lfIndex {
                    oversizeByteCount += chunk.distance(from: scanIndex, to: lfIndex)
                    let totalBytes = oversizeByteCount
                    isDrainingOversize = false
                    oversizeByteCount = 0
                    results.append(.failure(.recordTooLarge(byteCount: totalBytes, limit: maxRecordBytes)))
                    scanIndex = chunk.index(after: lfIndex)
                } else {
                    oversizeByteCount += chunk.distance(from: scanIndex, to: chunk.endIndex)
                    scanIndex = chunk.endIndex
                }
                continue
            }

            if let lfIndex {
                let segment = chunk[scanIndex..<lfIndex]
                var record: Data
                if buffer.isEmpty {
                    record = Data(segment)
                } else {
                    record = buffer
                    record.append(segment)
                    buffer.removeAll(keepingCapacity: true)
                }

                if record.last == 0x0D {
                    record.removeLast()
                }

                if record.count > maxRecordBytes {
                    results.append(.failure(.recordTooLarge(byteCount: record.count, limit: maxRecordBytes)))
                } else if !record.isEmpty {
                    if let line = String(data: record, encoding: .utf8) {
                        results.append(.success(line))
                    } else {
                        results.append(.failure(.invalidUTF8))
                    }
                }

                scanIndex = chunk.index(after: lfIndex)
            } else {
                let remaining = chunk[scanIndex..<chunk.endIndex]
                let projectedSize = buffer.count + remaining.count
                let canBufferTrailingCR = projectedSize == maxRecordBytes + 1 && remaining.last == 0x0D
                if projectedSize <= maxRecordBytes || canBufferTrailingCR {
                    buffer.append(remaining)
                } else {
                    oversizeByteCount = projectedSize
                    buffer.removeAll(keepingCapacity: false)
                    isDrainingOversize = true
                }
                scanIndex = chunk.endIndex
            }
        }

        return results
    }

    public mutating func finish() -> [Result<String, JSONLFramerError>] {
        if isDrainingOversize {
            let totalBytes = oversizeByteCount
            isDrainingOversize = false
            oversizeByteCount = 0
            return [.failure(.recordTooLarge(byteCount: totalBytes, limit: maxRecordBytes))]
        }

        guard !buffer.isEmpty else { return [] }

        let record = buffer
        buffer.removeAll(keepingCapacity: false)

        if record.count > maxRecordBytes {
            return [.failure(.recordTooLarge(byteCount: record.count, limit: maxRecordBytes))]
        }

        if let line = String(data: record, encoding: .utf8) {
            return [.success(line)]
        }
        return [.failure(.invalidUTF8)]
    }
}
