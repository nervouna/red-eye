import Foundation

public struct SafeRemoteURL: Equatable, Hashable, Sendable {
    public let host: String
    public let owner: String
    public let repository: String
    public let repositoryPath: String
    public let repositoryURL: URL

    public var displayHostAndRepo: String {
        "\(host)/\(repositoryPath)"
    }

    public init?(remote raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let parsedHost: String
        let parsedPort: Int?
        let rawPath: String

        if trimmed.contains("://") {
            guard let components = URLComponents(string: trimmed),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" || scheme == "ssh",
                  let host = components.host,
                  !host.isEmpty else {
                return nil
            }
            parsedHost = host.lowercased()
            parsedPort = scheme == "ssh" ? nil : components.port
            rawPath = components.path
        } else {
            guard let atIndex = trimmed.firstIndex(of: "@"),
                  let colonIndex = trimmed.firstIndex(of: ":"),
                  atIndex < colonIndex else {
                return nil
            }
            let userPart = trimmed[..<atIndex]
            let hostStart = trimmed.index(after: atIndex)
            let hostPart = trimmed[hostStart..<colonIndex]
            let pathStart = trimmed.index(after: colonIndex)
            let pathPart = trimmed[pathStart...]

            guard !userPart.isEmpty,
                  !userPart.contains(where: { $0.isWhitespace || $0 == "/" }),
                  !hostPart.isEmpty,
                  !hostPart.contains(where: { $0.isWhitespace || $0 == "/" }) else {
                return nil
            }
            parsedHost = String(hostPart).lowercased()
            parsedPort = nil
            rawPath = String(pathPart)
        }

        var segments = rawPath.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        guard segments.count >= 2 else {
            return nil
        }
        guard !segments.contains("..") && !segments.contains(".") else {
            return nil
        }

        var lastSegment = segments[segments.count - 1]
        if lastSegment.hasSuffix(".git"), lastSegment.count > 4 {
            lastSegment = String(lastSegment.dropLast(4))
        }
        segments[segments.count - 1] = lastSegment

        let owner = segments[0]
        let repository = lastSegment
        let repositoryPath = segments.joined(separator: "/")

        var safeComponents = URLComponents()
        safeComponents.scheme = "https"
        safeComponents.host = parsedHost
        safeComponents.port = parsedPort
        safeComponents.path = "/\(repositoryPath)"

        guard let safeURL = safeComponents.url else {
            return nil
        }

        self.host = parsedHost
        self.owner = owner
        self.repository = repository
        self.repositoryPath = repositoryPath
        self.repositoryURL = safeURL
    }

    public func commitURL(sha: String) -> URL? {
        let trimmed = sha.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, trimmed.count <= 64 else {
            return nil
        }
        let isHex = trimmed.unicodeScalars.allSatisfy { scalar in
            (48...57).contains(scalar.value)
                || (65...70).contains(scalar.value)
                || (97...102).contains(scalar.value)
        }
        guard isHex else {
            return nil
        }
        return repositoryURL.appending(path: "commit").appending(path: trimmed)
    }

    public static func sanitizeBrowserURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host,
              !host.isEmpty else {
            return nil
        }
        components.user = nil
        components.password = nil
        return components.url
    }

    public static func redactCredentials(in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "://[^/@\\s]+@") else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "://")
    }
}
