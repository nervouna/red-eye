import Foundation

public enum SessionTrashError: Error, Equatable, Sendable, LocalizedError {
    case cannotTrashActiveSession
    case cannotTrashEphemeralSession
    case missingSessionFile
    case trashFailed(String)

    public var errorDescription: String? {
        switch self {
        case .cannotTrashActiveSession:
            return "Cannot move an active conversation to Trash. End its worker first."
        case .cannotTrashEphemeralSession:
            return "Cannot move an unsaved or ephemeral conversation to Trash."
        case .missingSessionFile:
            return "The session file could not be found."
        case let .trashFailed(reason):
            return "Could not move session file to Trash: \(reason)"
        }
    }
}

public enum SessionFileOperations {
    public typealias TrashItemHandler = @Sendable (URL) throws -> URL?

    @discardableResult
    public static func trashClosedSession(
        row: LibraryConversationRow,
        activeWorkerFiles: Set<String> = [],
        fileManager: FileManager = .default,
        trashHandler: TrashItemHandler? = nil
    ) throws -> URL? {
        guard !row.hasActiveWorker else {
            throw SessionTrashError.cannotTrashActiveSession
        }
        guard !row.isEphemeral else {
            throw SessionTrashError.cannotTrashEphemeralSession
        }
        guard let fileURL = row.sessionFile else {
            throw SessionTrashError.missingSessionFile
        }

        let canonicalTarget = LibrarySessionIdentity.canonicalPath(for: fileURL)
        let canonicalActiveFiles = Set(
            activeWorkerFiles.map {
                LibrarySessionIdentity.canonicalPath(for: URL(fileURLWithPath: $0))
            }
        )
        guard !canonicalActiveFiles.contains(canonicalTarget) else {
            throw SessionTrashError.cannotTrashActiveSession
        }

        guard fileManager.fileExists(atPath: fileURL.path) else {
            throw SessionTrashError.missingSessionFile
        }

        do {
            if let trashHandler {
                return try trashHandler(fileURL)
            }
            var resultingURL: NSURL?
            try fileManager.trashItem(at: fileURL, resultingItemURL: &resultingURL)
            return resultingURL as URL?
        } catch let error as SessionTrashError {
            throw error
        } catch {
            throw SessionTrashError.trashFailed(error.localizedDescription)
        }
    }
}
