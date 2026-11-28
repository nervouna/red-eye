import Foundation

public enum PiExecutableResolverError: Error, Equatable, Sendable, LocalizedError {
    case missingExecutable(URL?)
    case notExecutable(URL)
    case unsupportedVersion(URL, PiVersion)
    case probeFailed(URL)

    public var errorDescription: String? {
        switch self {
        case let .missingExecutable(url):
            if let url { return "Pi was not found at \(url.path). Select an installed Pi executable." }
            return "Pi was not found on PATH. Install Pi or select its executable."
        case let .notExecutable(url):
            return "\(url.path) is not an executable file. Select an executable Pi installation."
        case let .unsupportedVersion(url, _):
            return "Pi at \(url.path) is older than 1.7.0. Update Pi or select another installation."
        case let .probeFailed(url):
            return "Could not read the Pi version at \(url.path). Run pi --version and check that Node is on PATH."
        }
    }
}

public struct ResolvedPiExecutable: Equatable, Sendable {
    public let executableURL: URL
    public let version: PiVersion
}

public actor PiExecutableResolver {
    private struct FileIdentity: Hashable {
        let url: URL
        let modificationDate: Date
        let fileSize: Int
    }

    private let searchPath: [String]
    private let environment: [String: String]
    private var cachedVersions: [URL: (FileIdentity, PiVersion)] = [:]
    private var inFlight: [FileIdentity: Task<PiVersion, Error>] = [:]

    public init(searchPath: [String]? = nil) {
        let environment = Self.launchEnvironment()
        self.environment = environment
        self.searchPath = searchPath ?? Self.absolutePathEntries(environment["PATH"])
    }

    public func resolve(executableURL: URL? = nil) async throws -> ResolvedPiExecutable {
        let file = try identify(executableURL ?? findOnPath())
        let version: PiVersion
        if let cached = cachedVersions[file.url], cached.0 == file {
            version = cached.1
        } else if let existing = inFlight[file] {
            version = try await existing.value
        } else {
            let probe = Task { [environment] in
                try await Self.probeVersion(file.url, environment: environment)
            }
            inFlight[file] = probe
            defer { inFlight[file] = nil }
            version = try await probe.value
            if (try? identify(file.url)) == file {
                cachedVersions[file.url] = (file, version)
            }
        }
        guard version.meetsBaseline else {
            throw PiExecutableResolverError.unsupportedVersion(file.url, version)
        }
        return ResolvedPiExecutable(executableURL: file.url, version: version)
    }

    private func findOnPath() throws -> URL {
        let manager = FileManager.default
        var unusable: URL?
        for directory in searchPath where directory.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "pi")
            guard manager.fileExists(atPath: candidate.path) else { continue }
            let resolved = candidate.resolvingSymlinksInPath()
            let isRegularFile = try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile
            if isRegularFile == true, manager.isExecutableFile(atPath: resolved.path) {
                return candidate
            }
            if unusable == nil { unusable = candidate }
        }
        if let unusable { throw PiExecutableResolverError.notExecutable(unusable) }
        throw PiExecutableResolverError.missingExecutable(nil)
    }

    private func identify(_ url: URL) throws -> FileIdentity {
        guard url.isFileURL else { throw PiExecutableResolverError.notExecutable(url) }
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        let manager = FileManager.default
        guard manager.fileExists(atPath: canonical.path) else {
            throw PiExecutableResolverError.missingExecutable(url)
        }
        let attributes = try? canonical.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
        guard attributes?.isRegularFile == true, manager.isExecutableFile(atPath: canonical.path) else {
            throw PiExecutableResolverError.notExecutable(url)
        }
        guard let modified = attributes?.contentModificationDate, let size = attributes?.fileSize else {
            throw PiExecutableResolverError.probeFailed(url)
        }
        return FileIdentity(url: canonical, modificationDate: modified, fileSize: size)
    }

    static func launchEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let standard = [
            "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/share/npm/bin",
            "\(home)/.npm-global/bin", "\(home)/.local/bin", "/usr/bin", "/bin"
        ]
        var seen = Set<String>()
        let paths = absolutePathEntries(environment["PATH"]) + standard
        environment["PATH"] = paths.filter { seen.insert($0).inserted }.joined(separator: ":")
        return environment
    }

    private static func absolutePathEntries(_ path: String?) -> [String] {
        (path ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    }

    private static func probeVersion(_ url: URL, environment: [String: String]) async throws -> PiVersion {
        let process = Process()
        let pipe = Pipe()
        let output = AsyncStream<Result<String, JSONLFramerError>>.makeStream(bufferingPolicy: .bufferingOldest(2))
        let exit = AsyncStream<Int32>.makeStream()
        let reader: PiPipeReader
        do {
            reader = try PiPipeReader(
                pipe.fileHandleForReading, maxRecordBytes: 4_096,
                onLine: { output.continuation.yield($0) },
                onClose: { output.continuation.finish() }
            )
        } catch {
            throw PiExecutableResolverError.probeFailed(url)
        }
        process.executableURL = url
        process.arguments = ["--version"]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = {
            reader.finish()
            exit.continuation.yield($0.terminationStatus)
            exit.continuation.finish()
        }
        do {
            try process.run()
        } catch {
            reader.finish()
            throw PiExecutableResolverError.probeFailed(url)
        }

        let deadline = Task {
            do {
                try await Task.sleep(for: .seconds(5))
                if process.isRunning { process.terminate() }
                try await Task.sleep(for: .milliseconds(500))
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            } catch {}
        }
        var exits = exit.stream.makeAsyncIterator()
        let status = await exits.next()
        deadline.cancel()
        await deadline.value

        var lines = output.stream.makeAsyncIterator()
        guard status == 0, case let .success(line)? = await lines.next(),
              let version = PiVersion(line), await lines.next() == nil else {
            throw PiExecutableResolverError.probeFailed(url)
        }
        return version
    }
}
