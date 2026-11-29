import Foundation

struct LibrarySessionSummary: Equatable, Sendable {
    let handle: SessionHandle
    let id: String?
    let file: URL?
    let directory: URL?
    let name: String?
    let status: LibraryConversationStatus
    let isEphemeral: Bool
    let hasWorker: Bool
    let createdAt: Date
    let lastActivity: Date?
    let fileModifiedAt: Date?

    init(_ state: SessionState, createdAt: Date, lastActivity: Date?, hasWorker: Bool, fileModifiedAt: Date? = nil) {
        handle = state.handle
        id = state.sessionId
        file = state.sessionFile
        directory = state.workingDirectory
        name = state.sessionName
        status = LibraryConversationStatus(rawValue: state.sidebarStatus.rawValue) ?? .draft
        isEphemeral = state.isEphemeral
        self.hasWorker = hasWorker
        self.createdAt = createdAt
        self.lastActivity = lastActivity
        self.fileModifiedAt = fileModifiedAt
    }

    func row(identity: LibrarySessionIdentity, diskRow: LibraryConversationRow?, pinned: Bool) -> LibraryConversationRow {
        let resolved = LibraryConversationRow.resolvedTitle(explicitName: name, firstUserLine: nil,
                                                           sessionId: id, isDraft: file == nil && id == nil)
        let title = resolved.hasExplicitName ? resolved.title : (diskRow?.title ?? resolved.title)
        let diskCreated = diskRow?.createdAt ?? .distantPast
        let diskUpdated = max(diskRow?.lastUpdated ?? .distantPast, fileModifiedAt ?? .distantPast)
        let created = file == nil ? createdAt : diskCreated
        let updated = lastActivity ?? (file == nil ? created : diskUpdated)
        let resolvedDirectory = directory ?? diskRow?.workingDirectory
        let missingWorkspace = !hasWorker && file != nil && (diskRow?.hasMissingWorkspace ?? (resolvedDirectory == nil))
        return LibraryConversationRow(identity: identity, sessionId: id ?? diskRow?.sessionId, sessionFile: file,
                                      workingDirectory: resolvedDirectory, title: title,
                                      hasExplicitName: resolved.hasExplicitName || diskRow?.hasExplicitName == true,
                                      isEphemeral: isEphemeral, isMissingFile: !hasWorker && diskRow?.isMissingFile == true,
                                      isPinned: pinned, status: status, lastUpdated: updated, createdAt: created,
                                      hasActiveWorker: hasWorker, hasUnreadableMetadata: directory == nil && file != nil,
                                      hasMissingWorkspace: missingWorkspace)
    }
}

extension LibraryConversationRow {
    func withPin(_ pinned: Bool) -> LibraryConversationRow {
        LibraryConversationRow(identity: identity, sessionId: sessionId, sessionFile: sessionFile,
                               workingDirectory: workingDirectory, title: title, hasExplicitName: hasExplicitName,
                               isEphemeral: isEphemeral, isMissingFile: isMissingFile, isPinned: pinned, status: status,
                               lastUpdated: lastUpdated, createdAt: createdAt, hasActiveWorker: hasActiveWorker,
                               hasUnreadableMetadata: hasUnreadableMetadata, hasMissingWorkspace: hasMissingWorkspace)
    }
}
