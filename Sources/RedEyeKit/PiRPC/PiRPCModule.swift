import Foundation

public enum PiRPCModule {
    public static let minimumPiVersion = PiVersion(major: 1, minor: 7, patch: 0)
}

public struct PiVersion: Sendable, Hashable, Comparable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public static let baseline = PiVersion(major: 1, minor: 7, patch: 0)

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public init?(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let withoutBuild = trimmed.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let parts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = String(parts[0])
        let prerelease: String?
        if parts.count == 2 {
            let suffix = String(parts[1])
            guard !suffix.isEmpty else { return nil }
            prerelease = suffix
        } else {
            prerelease = nil
        }

        let segments = core.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return nil }
        guard
            let major = Int(segments[0]), major >= 0,
            let minor = Int(segments[1]), minor >= 0,
            let patch = Int(segments[2]), patch >= 0,
            segments.allSatisfy({ $0.allSatisfy(\.isNumber) })
        else {
            return nil
        }

        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public var isSupported: Bool {
        meetsBaseline
    }

    public var meetsBaseline: Bool {
        self >= Self.baseline
    }

    public static func < (lhs: PiVersion, rhs: PiVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (nil, .some):
            return false
        case (.some, nil):
            return true
        case let (.some(l), .some(r)):
            return comparePrerelease(l, r)
        }
    }

    private static func comparePrerelease(_ lhs: String, _ rhs: String) -> Bool {
        let lParts = lhs.split(separator: ".", omittingEmptySubsequences: false)
        let rParts = rhs.split(separator: ".", omittingEmptySubsequences: false)
        for (l, r) in zip(lParts, rParts) {
            if l == r { continue }
            switch (Int(l), Int(r)) {
            case let (.some(li), .some(ri)):
                return li < ri
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            case (nil, nil):
                return l < r
            }
        }
        return lParts.count < rParts.count
    }
}
