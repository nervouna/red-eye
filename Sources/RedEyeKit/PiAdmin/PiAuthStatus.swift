import Foundation

enum PiAuthStatus: String, Decodable, Sendable {
    case ready
    case notReady = "not_ready"
    case invalid

    private struct Response: Decodable {
        let status: PiAuthStatus
    }

    static func check(executable: URL, directory: URL, provider: String?, model: String?) async throws -> Self {
        let arguments = try PiCLIHandoffService().buildArguments(for: .authCheck(provider: provider, model: model))
        let output = try await CancellableSubprocess.run(executableURL: executable, arguments: arguments,
                                              currentDirectoryURL: directory, environment: PiExecutableResolver.launchEnvironment())
        return try JSONDecoder().decode(Response.self, from: Data(output.stdout.utf8)).status
    }
}
