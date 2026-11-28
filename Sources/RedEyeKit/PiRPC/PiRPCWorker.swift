import Foundation

public enum PiRPCWorkerEvent: Equatable, Sendable {
    case inbound(PiRPCInboundRecord)
    case framingError(JSONLFramerError)
    case decodeError(String)
    case stderrLine(String)
    case terminated(exitCode: Int32, unexpected: Bool)

    var isDroppable: Bool {
        switch self {
        case .stderrLine:
            true
        case let .inbound(record):
            record.isDroppable
        case .framingError, .decodeError, .terminated:
            false
        }
    }
}

public enum PiRPCWorkerError: Error, Equatable, Sendable {
    case outboundQueueFull
    case outboundRecordTooLarge(limit: Int)
    case workerStopped
    case writeFailed
    case timedOut(commandId: String, commandType: String)
    case unknownOutcome(commandId: String, commandType: String)
}

public protocol PiRPCWorkerClient: Sendable {
    var generation: WorkerGeneration { get }
    var events: AsyncStream<PiRPCWorkerEvent> { get }
    func send(_ command: PiRPCCommand, timeout: Duration?) async throws -> PiRPCResponse
    func sendExtensionUIResponse(_ response: ExtensionUIResponse) async throws
    func shutdown() async
}

public actor PiRPCWorker: PiRPCWorkerClient {
    private enum Input: Sendable {
        case event(PiRPCWorkerEvent)
        case pipeClosed
        case exited(Int32)
    }

    private struct Pending {
        let type: String
        let startedAt: ContinuousClock.Instant
        let continuation: CheckedContinuation<PiRPCResponse, Error>
        let deadline: Task<Void, Never>?
        var wroteBytes = false
    }

    private enum WriteReceipt: Sendable {
        case command(String)
        case dialog(CheckedContinuation<Void, Error>)
    }

    private struct Outbound {
        let data: Data
        let receipt: WriteReceipt
    }

    private struct WriteResult: Sendable {
        let bytesWritten: Int
        let failed: Bool
    }

    private static let generations = WorkerGenerations()
    private static let shutdownGrace: Duration = .milliseconds(500)

    public nonisolated let generation: WorkerGeneration
    public nonisolated let events: AsyncStream<PiRPCWorkerEvent>
    public nonisolated let processIdentifier: Int32
    public private(set) var diagnostics = DiagnosticsLog()

    private let eventBuffer: BoundedStreamBuffer<PiRPCWorkerEvent>
    private let inputBuffer: BoundedStreamBuffer<Input>
    private let process: Process
    private let stdin: FileHandle
    private let writerQueue = DispatchQueue(label: "RedEye.PiRPC.stdin")
    private let maxRecordBytes: Int
    private let outboundQueueLimit: Int
    private var pending: [String: Pending] = [:]
    private var outbound: [Outbound] = []
    private var writer: Task<Void, Never>?
    private var escalation: Task<Void, Never>?
    private var stdinClosed = false
    private var stopping = false
    private var closedPipes = 0
    private var exitCode: Int32?
    private var finished = false
    private var recordedInboundOverflow = false
    private var shutdownWaiters: [CheckedContinuation<Void, Never>] = []

    public init(options: PiWorkerLaunchOptions) throws {
        let arguments = try options.arguments
        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        let inputBuffer = BoundedStreamBuffer<Input>(limit: options.inboundEventBufferLimit) { input in
            switch input {
            case let .event(event): event.isDroppable
            case .pipeClosed, .exited: false
            }
        }
        let eventBuffer = BoundedStreamBuffer<PiRPCWorkerEvent>(limit: options.inboundEventBufferLimit) { event in
            event.isDroppable
        }
        let stdinHandle = stdin.fileHandleForWriting
        try setNonblocking(stdinHandle.fileDescriptor)
        guard fcntl(stdinHandle.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let stdoutReader = try PiPipeReader(
            stdout.fileHandleForReading, maxRecordBytes: options.maxRecordBytes,
            onLine: { _ = inputBuffer.enqueue(.event(Self.decode($0))) },
            onClose: { _ = inputBuffer.enqueue(.pipeClosed) }
        )
        do {
            let stderrReader = try PiPipeReader(
                stderr.fileHandleForReading, maxRecordBytes: options.maxStderrLineBytes,
                onLine: { result in
                    switch result {
                    case let .success(line): _ = inputBuffer.enqueue(.event(.stderrLine(line)))
                    case .failure: _ = inputBuffer.enqueue(.event(.stderrLine("[Invalid or oversized stderr line]")))
                    }
                },
                onClose: { _ = inputBuffer.enqueue(.pipeClosed) }
            )
            process.executableURL = options.executableURL
            process.currentDirectoryURL = options.workingDirectoryURL
            process.arguments = arguments
            process.environment = PiExecutableResolver.launchEnvironment()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = stderr
            process.terminationHandler = { child in
                _ = inputBuffer.enqueue(.exited(child.terminationStatus))
                stdoutReader.finish()
                stderrReader.finish()
            }
            do {
                try process.run()
            } catch {
                stderrReader.finish()
                throw error
            }
        } catch {
            stdoutReader.finish()
            throw error
        }

        self.generation = Self.generations.allocate()
        self.process = process
        self.processIdentifier = process.processIdentifier
        self.stdin = stdinHandle
        self.inputBuffer = inputBuffer
        self.eventBuffer = eventBuffer
        self.events = AsyncStream(
            unfolding: { await eventBuffer.next() },
            onCancel: { eventBuffer.cancel() }
        )
        self.maxRecordBytes = options.maxRecordBytes
        self.outboundQueueLimit = options.outboundQueueLimit
        diagnostics.record(workerGeneration: generation, category: .lifecycle, recordType: "spawn", summary: "")

        Task { [self] in
            while let message = await inputBuffer.next() {
                await receive(message)
                if await finished { break }
            }
            inputBuffer.finish()
        }
    }

    public func send(_ command: PiRPCCommand, timeout: Duration? = nil) async throws -> PiRPCResponse {
        try checkAdmission()
        let envelope = PiRPCCommandEnvelope(command: command)
        let data = try envelope.encodeLineData()
        try checkRecordSize(data)
        let id = envelope.id
        let type = command.wireType
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let deadline = timeout.map { duration in
                    Task { [weak self] in
                        do {
                            try await Task.sleep(for: duration)
                        } catch { return }
                        await self?.abandon(id, error: PiRPCWorkerError.timedOut(commandId: id, commandType: type))
                    }
                }
                pending[id] = Pending(type: type, startedAt: .now, continuation: continuation, deadline: deadline)
                record(.command, type: type)
                outbound.append(Outbound(data: data, receipt: .command(id)))
                startNextWrite()
            }
        } onCancel: {
            Task { await self.abandon(id, error: CancellationError()) }
        }
    }

    public func sendExtensionUIResponse(_ response: ExtensionUIResponse) async throws {
        try checkAdmission()
        let data = try response.encodeLineData()
        try checkRecordSize(data)
        try await withCheckedThrowingContinuation { continuation in
            record(.extensionUI, type: "extension_ui_response")
            outbound.append(Outbound(data: data, receipt: .dialog(continuation)))
            startNextWrite()
        }
    }

    public func shutdown() async {
        if !stopping, exitCode == nil, process.isRunning {
            stopping = true
            stopWriting()
        }
        if !finished {
            await withCheckedContinuation { shutdownWaiters.append($0) }
        }
    }

    private func checkAdmission() throws {
        try Task.checkCancellation()
        guard !stopping, !stdinClosed, exitCode == nil else { throw PiRPCWorkerError.workerStopped }
        let active = writer == nil ? 0 : 1
        guard outbound.count + active < outboundQueueLimit else { throw PiRPCWorkerError.outboundQueueFull }
    }

    private func checkRecordSize(_ data: Data) throws {
        guard data.count - 1 <= maxRecordBytes else {
            throw PiRPCWorkerError.outboundRecordTooLarge(limit: maxRecordBytes)
        }
    }

    private func abandon(_ id: String, error: Error) {
        guard let request = takePending(id) else { return }
        outbound.removeAll {
            guard case let .command(queuedID) = $0.receipt else { return false }
            return queuedID == id
        }
        request.continuation.resume(throwing: error)
    }

    private func takePending(_ id: String) -> Pending? {
        let request = pending.removeValue(forKey: id)
        request?.deadline?.cancel()
        return request
    }

    private func startNextWrite() {
        guard writer == nil, !outbound.isEmpty else { return }
        let next = outbound.removeFirst()
        let descriptor = stdin.fileDescriptor
        writer = Task {
            let result = await Self.write(next.data, to: descriptor, queue: writerQueue)
            writeCompleted(next.receipt, result: result)
        }
    }

    private func writeCompleted(_ receipt: WriteReceipt, result: WriteResult) {
        writer = nil
        switch receipt {
        case let .command(id):
            if result.bytesWritten > 0 {
                pending[id]?.wroteBytes = true
            } else if result.failed {
                let error: PiRPCWorkerError = stopping || exitCode != nil ? .workerStopped : .writeFailed
                takePending(id)?.continuation.resume(throwing: error)
            }
        case let .dialog(continuation):
            if result.failed {
                continuation.resume(throwing: PiRPCWorkerError.writeFailed)
            } else {
                continuation.resume()
            }
        }
        if result.failed || stopping || exitCode != nil {
            stopWriting()
        } else {
            startNextWrite()
        }
        finishIfReady()
    }

    private func stopWriting() {
        for entry in outbound {
            switch entry.receipt {
            case let .command(id): takePending(id)?.continuation.resume(throwing: PiRPCWorkerError.workerStopped)
            case let .dialog(continuation): continuation.resume(throwing: PiRPCWorkerError.workerStopped)
            }
        }
        outbound.removeAll()
        if let writer {
            writer.cancel()
            return
        }
        if !stdinClosed {
            try? stdin.close()
            stdinClosed = true
        }
        guard stopping, exitCode == nil, escalation == nil else { return }
        escalation = Task {
            do {
                try await Task.sleep(for: Self.shutdownGrace)
                if process.isRunning {
                    record(.lifecycle, type: "sigterm")
                    process.terminate()
                }
                try await Task.sleep(for: Self.shutdownGrace)
                if process.isRunning {
                    record(.lifecycle, type: "sigkill")
                    kill(process.processIdentifier, SIGKILL)
                }
            } catch {}
        }
    }

    private func receive(_ message: Input) async {
        if inputBuffer.consumeOverflow() {
            recordInboundOverflowIfNeeded()
        }
        switch message {
        case let .event(event):
            record(event)
            if eventBuffer.enqueue(event) {
                recordInboundOverflowIfNeeded()
            }
        case .pipeClosed:
            closedPipes += 1
        case let .exited(code):
            exitCode = code
            let task = escalation
            task?.cancel()
            stopWriting()
            await task?.value
            escalation = nil
        }
        finishIfReady()
    }

    private func recordInboundOverflowIfNeeded() {
        guard !recordedInboundOverflow else { return }
        recordedInboundOverflow = true
        record(.error, type: "inbound_buffer_overflow", summary: "Dropped excess droppable inbound events")
    }

    private func finishIfReady() {
        guard !finished, let exitCode, closedPipes == 2, writer == nil, escalation == nil else { return }
        finished = true
        for (id, request) in pending {
            request.deadline?.cancel()
            let error: PiRPCWorkerError = request.wroteBytes
                ? .unknownOutcome(commandId: id, commandType: request.type)
                : .workerStopped
            request.continuation.resume(throwing: error)
        }
        pending.removeAll()
        record(.lifecycle, type: "exit", exitStatus: exitCode)
        _ = eventBuffer.enqueue(.terminated(exitCode: exitCode, unexpected: !stopping))
        eventBuffer.finish()
        for waiter in shutdownWaiters { waiter.resume() }
        shutdownWaiters.removeAll()
    }

    private func record(_ event: PiRPCWorkerEvent) {
        switch event {
        case let .inbound(.response(response)):
            guard let id = response.id, let request = takePending(id) else {
                record(.response, type: "unmatched_response")
                return
            }
            let elapsed = request.startedAt.duration(to: .now).components
            let durationMs = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
            record(.response, type: request.type, durationMs: durationMs, summary: response.success ? "Accepted" : "Rejected")
            request.continuation.resume(returning: response)
        case let .inbound(.event(event)):
            record(.event, type: event.eventType)
        case let .inbound(.unknownInformational(type)):
            let isIdentifier = type.utf8.prefix(81).allSatisfy { byte in
                (97...122).contains(byte) || (65...90).contains(byte) || (48...57).contains(byte) || byte == 95
            }
            let safeType = isIdentifier && type.utf8.count <= 80 ? type : "unknown_informational"
            record(.event, type: safeType)
        case let .inbound(.extensionUIRequest(request)):
            record(.extensionUI, type: request.methodName)
        case .framingError:
            record(.framing, type: "stdout_framing_error")
        case .decodeError:
            record(.error, type: "stdout_decode_error")
        case .stderrLine:
            record(.error, type: "stderr", summary: "Pi wrote to stderr (content omitted)")
        case .terminated:
            break
        }
    }

    private func record(
        _ category: DiagnosticCategory, type: String, durationMs: Double? = nil,
        exitStatus: Int32? = nil, summary: String = ""
    ) {
        diagnostics.record(
            workerGeneration: generation, category: category, recordType: type,
            durationMs: durationMs, exitStatus: exitStatus, summary: summary
        )
    }

    private static func decode(_ result: Result<String, JSONLFramerError>) -> PiRPCWorkerEvent {
        switch result {
        case let .failure(error):
            return .framingError(error)
        case let .success(line):
            do {
                return .inbound(try PiRPCInboundRecord.decode(line: line))
            } catch PiRPCDecodeError.invalidField(name: "method", detail: _) {
                return .decodeError("Pi sent an unsupported extension UI request.")
            } catch {
                return .decodeError("Pi sent a malformed RPC record.")
            }
        }
    }

    private static func write(_ data: Data, to descriptor: Int32, queue: DispatchQueue) async -> WriteResult {
        var offset = 0
        while offset < data.count, !Task.isCancelled {
            let start = offset
            let count: Int? = await withCheckedContinuation { continuation in
                queue.async {
                    let count = data.withUnsafeBytes { buffer -> Int in
                        guard let address = buffer.baseAddress else { return 0 }
                        return Darwin.write(descriptor, address.advanced(by: start), buffer.count - start)
                    }
                    if count >= 0 {
                        continuation.resume(returning: count)
                    } else if errno == EINTR {
                        continuation.resume(returning: 0)
                    } else if errno == EAGAIN {
                        var ready = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                        _ = poll(&ready, 1, 25)
                        continuation.resume(returning: 0)
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
            guard let count else { break }
            offset += count
        }
        return WriteResult(bytesWritten: offset, failed: offset < data.count)
    }
}

private final class WorkerGenerations: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = WorkerGeneration.initial

    func allocate() -> WorkerGeneration {
        lock.withLock { generation.increment() }
    }
}

final class PiPipeReader: @unchecked Sendable {
    private static let darwinFIONREAD: UInt = 0x4004667f

    private let queue = DispatchQueue(label: "RedEye.PiRPC.reader")
    private let source: DispatchSourceRead
    private let handle: FileHandle
    private let onLine: @Sendable (Result<String, JSONLFramerError>) -> Void
    private var framer: JSONLFramer

    init(
        _ handle: FileHandle,
        maxRecordBytes: Int,
        onLine: @escaping @Sendable (Result<String, JSONLFramerError>) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) throws {
        let descriptor = handle.fileDescriptor
        try setNonblocking(descriptor)
        self.handle = handle
        self.onLine = onLine
        self.framer = JSONLFramer(maxRecordBytes: maxRecordBytes)
        self.source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in _ = self?.read(upTo: 16_384) }
        source.setCancelHandler {
            try? handle.close()
            onClose()
        }
        source.activate()
    }

    func finish() {
        queue.async { [self] in
            guard !source.isCancelled else { return }
            var available: Int32 = 0
            if ioctl(handle.fileDescriptor, Self.darwinFIONREAD, &available) == 0 {
                while available > 0 {
                    let readCount = read(upTo: min(Int(available), 16_384))
                    guard readCount > 0 else { break }
                    available -= Int32(readCount)
                }
            }
            close()
        }
    }

    private func read(upTo limit: Int) -> Int {
        guard !source.isCancelled else { return 0 }
        var buffer = Data(count: limit)
        var count: Int
        repeat {
            count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(handle.fileDescriptor, bytes.baseAddress, limit)
            }
        } while count < 0 && errno == EINTR
        if count > 0 {
            buffer.count = count
            framer.append(buffer).forEach(onLine)
        } else if count == 0 || errno != EAGAIN {
            close()
        }
        return count
    }

    private func close() {
        guard !source.isCancelled else { return }
        framer.finish().forEach(onLine)
        source.cancel()
    }
}

private func setNonblocking(_ descriptor: Int32) throws {
    let flags = fcntl(descriptor, F_GETFL)
    guard flags != -1, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != -1 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private final class BoundedStreamBuffer<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private let isDroppable: @Sendable (Element) -> Bool
    private var items: [Element] = []
    private var head = 0
    private var waiter: CheckedContinuation<Element?, Never>?
    private var finished = false
    private var cancelled = false
    private var overflowOccurred = false

    init(limit: Int, isDroppable: @escaping @Sendable (Element) -> Bool) {
        self.limit = max(1, limit)
        self.isDroppable = isDroppable
    }

    func enqueue(_ element: Element) -> Bool {
        lock.lock()
        if finished || cancelled {
            lock.unlock()
            return false
        }
        if let continuation = waiter {
            waiter = nil
            lock.unlock()
            continuation.resume(returning: element)
            return false
        }
        var dropped = false
        let count = items.count - head
        if count < limit {
            items.append(element)
        } else if let evictIndex = items[head...].firstIndex(where: isDroppable) {
            if evictIndex == head {
                head += 1
            } else {
                items.remove(at: evictIndex)
            }
            items.append(element)
            overflowOccurred = true
            dropped = true
        } else if isDroppable(element) {
            overflowOccurred = true
            dropped = true
        } else {
            items.append(element)
        }
        compactIfNeeded()
        lock.unlock()
        return dropped
    }

    func consumeOverflow() -> Bool {
        lock.lock()
        let occurred = overflowOccurred
        overflowOccurred = false
        lock.unlock()
        return occurred
    }

    func next() async -> Element? {
        await withCheckedContinuation { continuation in
            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(returning: nil)
                return
            }
            if head < items.count {
                let element = items[head]
                head += 1
                compactIfNeeded()
                lock.unlock()
                continuation.resume(returning: element)
                return
            }
            if finished {
                lock.unlock()
                continuation.resume(returning: nil)
                return
            }
            waiter = continuation
            lock.unlock()
        }
    }

    func finish() {
        lock.lock()
        finished = true
        let continuation = waiter
        waiter = nil
        lock.unlock()
        continuation?.resume(returning: nil)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        items.removeAll(keepingCapacity: false)
        head = 0
        let continuation = waiter
        waiter = nil
        lock.unlock()
        continuation?.resume(returning: nil)
    }

    private func compactIfNeeded() {
        if head == items.count {
            items.removeAll(keepingCapacity: true)
            head = 0
        } else if head >= 64 && head * 2 >= items.count {
            items.removeFirst(head)
            head = 0
        }
    }
}
