import Foundation

public enum ComposerAttachment: Identifiable, Equatable, Hashable, Sendable {
    case pathReference(URL, displayPath: String)
    case textFile(URL, content: String, byteCount: Int)
    case image(id: UUID, filename: String, mimeType: String, base64Data: String, byteCount: Int)

    var isImage: Bool {
        if case .image = self { return true }
        return false
    }

    var displayName: String {
        switch self {
        case let .pathReference(_, path): path
        case let .textFile(url, _, _): url.lastPathComponent
        case let .image(_, filename, _, _, _): filename
        }
    }

    public var id: String {
        switch self {
        case let .pathReference(url, displayPath):
            return "path:\(url.path):\(displayPath)"
        case let .textFile(url, _, _):
            return "text:\(url.path)"
        case let .image(id, _, _, _, _):
            return "image:\(id.uuidString)"
        }
    }
}

public struct ComposerAttachmentLimits: Equatable, Hashable, Sendable {
    public static let `default` = ComposerAttachmentLimits()

    public let maxTextFileBytes: Int
    public let maxImageBytes: Int

    public init(maxTextFileBytes: Int = 512 * 1024, maxImageBytes: Int = 10 * 1024 * 1024) {
        self.maxTextFileBytes = max(1, maxTextFileBytes)
        self.maxImageBytes = max(1, maxImageBytes)
    }
}

public struct ComposerImagePolicy: Equatable, Hashable, Sendable {
    public static let `default` = ComposerImagePolicy()

    public let blockImages: Bool
    public let modelSupportsImages: Bool

    public init(blockImages: Bool = false, modelSupportsImages: Bool = true) {
        self.blockImages = blockImages
        self.modelSupportsImages = modelSupportsImages
    }
}

public enum ComposerAttachmentError: Error, LocalizedError, Equatable, Sendable {
    case textFileTooLarge(filename: String, byteCount: Int, limit: Int)
    case imageTooLarge(filename: String, byteCount: Int, limit: Int)
    case imagesBlockedBySettings
    case modelDoesNotSupportImages
    case unreadableFile(path: String, detail: String)
    case invalidUTF8TextFile(filename: String)
    case unsupportedImageType(filename: String)
    case emptyImage(filename: String)
    case totalAttachmentsTooLarge

    public var errorDescription: String? {
        switch self {
        case let .textFileTooLarge(filename, byteCount, limit):
            return "'\(filename)' is \(byteCount) bytes, exceeding the \(limit)-byte text attachment limit."
        case let .imageTooLarge(filename, byteCount, limit):
            return "'\(filename)' is \(byteCount) bytes, exceeding the \(limit)-byte image attachment limit."
        case .imagesBlockedBySettings:
            return "Image attachments are blocked by Pi image settings (blockImages)."
        case .modelDoesNotSupportImages:
            return "The selected model does not support image attachments."
        case let .unreadableFile(path, detail):
            return "Could not read '\(path)': \(detail)"
        case let .invalidUTF8TextFile(filename):
            return "'\(filename)' is not valid UTF-8 text."
        case let .unsupportedImageType(filename):
            return "'\(filename)' is not a supported image type."
        case let .emptyImage(filename):
            return "'\(filename)' is empty."
        case .totalAttachmentsTooLarge:
            return "Attachments together exceed the 14 MiB encoded size limit."
        }
    }
}

public struct ComposerPromptPayload: Equatable, Hashable, Sendable {
    public let message: String
    public let images: [PiImageContent]

    public init(message: String, images: [PiImageContent]) {
        self.message = message
        self.images = images
    }

    public func makeRPCCommand(streamingBehavior: StreamingBehavior? = nil) -> PiRPCCommand {
        .prompt(
            message: message,
            images: images.isEmpty ? nil : images,
            streamingBehavior: streamingBehavior
        )
    }
}

public enum ComposerAttachmentValidator {
    public static let supportedImageMIMETypes: Set<String> = [
        "image/png",
        "image/jpeg",
        "image/gif",
        "image/webp"
    ]

    public static func makeTextFile(
        url: URL,
        limits: ComposerAttachmentLimits = .default
    ) throws -> ComposerAttachment {
        let data = try readFile(url, upTo: limits.maxTextFileBytes)
        return try makeTextFile(url: url, data: data, limits: limits)
    }

    public static func makeTextFile(
        url: URL,
        data: Data,
        limits: ComposerAttachmentLimits = .default
    ) throws -> ComposerAttachment {
        let byteCount = data.count
        let filename = url.lastPathComponent
        if byteCount > limits.maxTextFileBytes {
            throw ComposerAttachmentError.textFileTooLarge(
                filename: filename,
                byteCount: byteCount,
                limit: limits.maxTextFileBytes
            )
        }
        guard let content = String(data: data, encoding: .utf8) else {
            throw ComposerAttachmentError.invalidUTF8TextFile(filename: filename)
        }
        return .textFile(url, content: content, byteCount: byteCount)
    }

    public static func makeImage(
        id: UUID = UUID(),
        filename: String,
        mimeType: String,
        data: Data,
        limits: ComposerAttachmentLimits = .default,
        policy: ComposerImagePolicy = .default
    ) throws -> ComposerAttachment {
        try validateImagePolicy(policy)
        let normalizedMIME = mimeType.lowercased()
        guard supportedImageMIMETypes.contains(normalizedMIME) else {
            throw ComposerAttachmentError.unsupportedImageType(filename: filename)
        }
        guard !data.isEmpty else {
            throw ComposerAttachmentError.emptyImage(filename: filename)
        }
        let byteCount = data.count
        if byteCount > limits.maxImageBytes {
            throw ComposerAttachmentError.imageTooLarge(
                filename: filename,
                byteCount: byteCount,
                limit: limits.maxImageBytes
            )
        }
        return .image(
            id: id,
            filename: filename,
            mimeType: normalizedMIME,
            base64Data: data.base64EncodedString(),
            byteCount: byteCount
        )
    }

    static func readFile(_ url: URL, upTo limit: Int) throws -> Data {
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            return try file.read(upToCount: limit + 1) ?? Data()
        } catch {
            throw ComposerAttachmentError.unreadableFile(path: url.path, detail: error.localizedDescription)
        }
    }

    static func validateTotalSize(_ attachments: [ComposerAttachment]) throws {
        var total = 0
        for attachment in attachments {
            switch attachment {
            case let .textFile(_, _, bytes): total += bytes
            case let .image(_, _, _, data, _): total += data.utf8.count
            case let .pathReference(_, path): total += path.utf8.count
            }
        }
        if total > 14 * 1024 * 1024 { throw ComposerAttachmentError.totalAttachmentsTooLarge }
    }

    public static func validateForSubmission(
        attachments: [ComposerAttachment],
        limits: ComposerAttachmentLimits = .default,
        policy: ComposerImagePolicy = .default
    ) throws {
        for attachment in attachments {
            switch attachment {
            case .pathReference:
                break
            case let .textFile(url, _, byteCount):
                if byteCount > limits.maxTextFileBytes {
                    throw ComposerAttachmentError.textFileTooLarge(
                        filename: url.lastPathComponent,
                        byteCount: byteCount,
                        limit: limits.maxTextFileBytes
                    )
                }
            case let .image(_, filename, mimeType, base64Data, byteCount):
                try validateImagePolicy(policy)
                if !supportedImageMIMETypes.contains(mimeType.lowercased()) {
                    throw ComposerAttachmentError.unsupportedImageType(filename: filename)
                }
                if base64Data.isEmpty || byteCount <= 0 {
                    throw ComposerAttachmentError.emptyImage(filename: filename)
                }
                if byteCount > limits.maxImageBytes {
                    throw ComposerAttachmentError.imageTooLarge(
                        filename: filename,
                        byteCount: byteCount,
                        limit: limits.maxImageBytes
                    )
                }
            }
        }
    }

    public static func composePrompt(
        text: String,
        attachments: [ComposerAttachment],
        limits: ComposerAttachmentLimits = .default,
        policy: ComposerImagePolicy = .default
    ) throws -> ComposerPromptPayload {
        try validateForSubmission(attachments: attachments, limits: limits, policy: policy)

        var sections: [String] = []
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedText.isEmpty {
            sections.append(trimmedText)
        }

        var referencedPaths: [String] = []
        var images: [PiImageContent] = []

        for attachment in attachments {
            switch attachment {
            case let .pathReference(_, displayPath):
                if !containsStandalonePathToken(displayPath, in: trimmedText) {
                    referencedPaths.append(displayPath)
                }
            case let .textFile(url, content, _):
                let header = url.path
                sections.append("<file path=\"\(header)\">\n\(content)\n</file>")
            case let .image(_, _, mimeType, base64Data, _):
                images.append(PiImageContent(data: base64Data, mimeType: mimeType))
            }
        }

        if !referencedPaths.isEmpty {
            let listing = referencedPaths.map { "- \($0)" }.joined(separator: "\n")
            sections.append("Referenced files:\n\(listing)")
        }

        return ComposerPromptPayload(
            message: sections.joined(separator: "\n\n"),
            images: images
        )
    }

    private static func containsStandalonePathToken(_ token: String, in text: String) -> Bool {
        guard !token.isEmpty else { return false }
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: token, range: searchStart..<text.endIndex)
        {
            if isTokenStartBoundary(in: text, before: range.lowerBound),
               isTokenEndBoundary(in: text, at: range.upperBound)
            {
                return true
            }
            searchStart = text.index(after: range.lowerBound)
        }
        return false
    }

    private static func isTokenStartBoundary(in text: String, before index: String.Index) -> Bool {
        guard index > text.startIndex else { return true }
        let previous = text[text.index(before: index)]
        return previous.isWhitespace || ["@", "\"", "'", "`", "(", "[", "{"].contains(previous)
    }

    private static func isTokenEndBoundary(in text: String, at index: String.Index) -> Bool {
        guard index < text.endIndex else { return true }
        let next = text[index]
        return next.isWhitespace || ["\"", "'", "`", ")", "]", "}", ",", ":", ";", "!", "?"].contains(next)
    }

    static func validateImagePolicy(_ policy: ComposerImagePolicy) throws {
        if policy.blockImages {
            throw ComposerAttachmentError.imagesBlockedBySettings
        }
        if !policy.modelSupportsImages {
            throw ComposerAttachmentError.modelDoesNotSupportImages
        }
    }
}
