import Foundation
import RedEyeKit
import Testing

@Suite("PiRPC Framing Tests")
struct PiRPCFramingTests {
    @Test("Splits LF and CRLF records and strips optional CR")
    func splitsLFAndCRLF() throws {
        var framer = JSONLFramer()
        let input = Data("{\"a\":1}\n{\"b\":2}\r\n{\"c\":3}\n".utf8)
        let records = framer.append(input)

        #expect(records == [
            .success("{\"a\":1}"),
            .success("{\"b\":2}"),
            .success("{\"c\":3}")
        ])
        #expect(framer.finish().isEmpty)
    }

    @Test("Preserves multi-byte UTF-8 emoji and CJK split across arbitrary chunk boundaries")
    func splitMultiByteUTF8AcrossChunks() throws {
        let payload = "{\"text\":\"你好世界🚀🎉\"}"
        let fullData = Data((payload + "\n").utf8)

        for splitIndex in 1..<fullData.count {
            var framer = JSONLFramer()
            let first = fullData.subdata(in: 0..<splitIndex)
            let second = fullData.subdata(in: splitIndex..<fullData.count)

            var results = framer.append(first)
            results.append(contentsOf: framer.append(second))
            results.append(contentsOf: framer.finish())

            #expect(results == [.success(payload)])
        }
    }

    @Test("Does not split on Unicode line separators U+2028 and U+2029 inside JSON strings")
    func unicodeLineSeparatorsInsideJSON() throws {
        let payload = "{\"text\":\"line1\u{2028}line2\u{2029}line3\"}"
        var framer = JSONLFramer()

        let records = framer.append(Data((payload + "\n").utf8))
        #expect(records == [.success(payload)])
    }

    @Test("Drains oversize record to next LF and emits recordTooLarge while subsequent valid records decode")
    func oversizeRecordDrainsAndRecovers() throws {
        var framer = JSONLFramer(maxRecordBytes: 16)
        let oversize = String(repeating: "x", count: 32)
        let chunk1 = Data(("{\"big\":\"" + oversize).utf8)
        let chunk2 = Data("\"}\n{\"ok\":true}\n".utf8)

        let first = framer.append(chunk1)
        #expect(first.isEmpty)

        let second = framer.append(chunk2)
        #expect(second.count == 2)
        if case let .failure(.recordTooLarge(byteCount, limit)) = second[0] {
            #expect(byteCount > 16)
            #expect(limit == 16)
        } else {
            Issue.record("Expected recordTooLarge failure, got \(second[0])")
        }
        #expect(second[1] == .success("{\"ok\":true}"))
    }

    @Test("Flushes trailing non-empty record or reports oversize on finish")
    func finishFlushesTrailingOrReportsOversize() throws {
        var normalFramer = JSONLFramer()
        #expect(normalFramer.append(Data("{\"tail\":1}".utf8)).isEmpty)
        #expect(normalFramer.finish() == [.success("{\"tail\":1}")])
        #expect(normalFramer.finish().isEmpty)

        var oversizeFramer = JSONLFramer(maxRecordBytes: 8)
        #expect(oversizeFramer.append(Data("123456789".utf8)).isEmpty)
        let finished = oversizeFramer.finish()
        #expect(finished == [.failure(.recordTooLarge(byteCount: 9, limit: 8))])
    }

    @Test("Reports invalid UTF-8 bytes as invalidUTF8 error without corrupting subsequent records")
    func invalidUTF8ReportsErrorAndRecovers() throws {
        var framer = JSONLFramer()
        var data = Data([0xFF, 0xFE, 0x0A])
        data.append(Data("{\"ok\":1}\n".utf8))

        let records = framer.append(data)
        #expect(records == [
            .failure(.invalidUTF8),
            .success("{\"ok\":1}")
        ])
    }

    @Test("Allows exact maxRecordBytes payload with CRLF in one chunk or split across chunks")
    func exactMaxRecordBytesWithCRLF() throws {
        var singleChunkFramer = JSONLFramer(maxRecordBytes: 2)
        #expect(singleChunkFramer.append(Data("{}\r\n".utf8)) == [.success("{}")])
        #expect(singleChunkFramer.finish().isEmpty)

        var splitChunkFramer = JSONLFramer(maxRecordBytes: 2)
        #expect(splitChunkFramer.append(Data("{}\r".utf8)).isEmpty)
        #expect(splitChunkFramer.append(Data("\n".utf8)) == [.success("{}")])
        #expect(splitChunkFramer.finish().isEmpty)
    }

    @Test("Rejects buffered trailing CR at maxRecordBytes boundary when not followed by LF")
    func bufferedTrailingCRNotFollowedByLF() throws {
        var nonLFFramer = JSONLFramer(maxRecordBytes: 2)
        #expect(nonLFFramer.append(Data("{}\r".utf8)).isEmpty)
        let nonLFResults = nonLFFramer.append(Data("x\n{}\n".utf8))
        #expect(nonLFResults == [
            .failure(.recordTooLarge(byteCount: 4, limit: 2)),
            .success("{}")
        ])
        #expect(nonLFFramer.finish().isEmpty)

        var doubleCRFramer = JSONLFramer(maxRecordBytes: 2)
        #expect(doubleCRFramer.append(Data("{}\r".utf8)).isEmpty)
        let doubleCRResults = doubleCRFramer.append(Data("\r\n{}\n".utf8))
        #expect(doubleCRResults == [
            .failure(.recordTooLarge(byteCount: 3, limit: 2)),
            .success("{}")
        ])
        #expect(doubleCRFramer.finish().isEmpty)

        var eofFramer = JSONLFramer(maxRecordBytes: 2)
        #expect(eofFramer.append(Data("{}\r".utf8)).isEmpty)
        #expect(eofFramer.finish() == [.failure(.recordTooLarge(byteCount: 3, limit: 2))])
    }
}
