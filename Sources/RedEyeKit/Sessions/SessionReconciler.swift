import Foundation

public enum SessionReconciler {
    public static func projectActiveBranch(
        entriesById: [String: JSONValue],
        leafId: String?
    ) -> [TimelineRow] {
        guard let leafId else {
            return []
        }

        var orderedEntries: [JSONValue] = []
        var visited = Set<String>()
        var currentId: String? = leafId

        while let id = currentId, !visited.contains(id), let entry = entriesById[id] {
            visited.insert(id)
            orderedEntries.append(entry)
            currentId = entry["parentId"]?.stringValue
        }

        orderedEntries.reverse()
        return orderedEntries.compactMap(projectEntry)
    }

    public static func projectEntry(_ entry: JSONValue) -> TimelineRow? {
        guard let object = entry.objectValue,
              let type = object["type"]?.stringValue,
              let id = object["id"]?.stringValue else {
            return nil
        }
        let parentId = object["parentId"]?.stringValue
        let rowIdentity = TimelineRowIdentity.entry(id)

        switch type {
        case "message":
            guard let message = object["message"] else { return nil }
            return TimelineMessageParser.parseMessageRow(
                message: message,
                id: rowIdentity,
                entryId: id,
                parentId: parentId,
                isStreaming: false
            )

        case "compaction":
            let summary = object["summary"]?.stringValue ?? ""
            let tokensBefore = object["tokensBefore"]?.intValue
            return TimelineRow(
                id: rowIdentity,
                entryId: id,
                parentId: parentId,
                content: .compactionSummary(summary: summary, tokensBefore: tokensBefore)
            )

        case "branch_summary":
            let summary = object["summary"]?.stringValue ?? ""
            let fromId = object["fromId"]?.stringValue
            return TimelineRow(
                id: rowIdentity,
                entryId: id,
                parentId: parentId,
                content: .branchSummary(summary: summary, fromId: fromId)
            )

        case "custom_message":
            let display = object["display"]?.boolValue ?? true
            guard display else { return nil }
            let customType = object["customType"]?.stringValue ?? "custom"
            let text = TimelineMessageParser.extractPlainText(from: object["content"])
            return TimelineRow(
                id: rowIdentity,
                entryId: id,
                parentId: parentId,
                content: .custom(customType: customType, content: text, display: display)
            )

        case "model_change",
             "thinking_level_change",
             "usage",
             "context_edit",
             "custom",
             "label",
             "session_info":
            return nil

        default:
            return nil
        }
    }

    @discardableResult
    public static func applyEntriesResult(
        state: inout SessionState,
        result: GetEntriesResult,
        wasIncremental: Bool
    ) -> Bool {
        if !wasIncremental {
            state.entriesById.removeAll()
            state.historyTruncated = false
        }

        for entry in result.entries {
            if let entryId = entry["id"]?.stringValue {
                state.entriesById[entryId] = entry
                state.lastAppendedEntryId = entryId
            }
        }

        state.activeLeafId = result.leafId

        if let leafId = state.activeLeafId, state.entriesById[leafId] == nil {
            return false
        }

        state.authoritativeRows = projectActiveBranch(
            entriesById: state.entriesById,
            leafId: state.activeLeafId
        )
        state.streamingOverlay.clear()
        state.tools = state.tools.filter { $0.value.isActive }
        return true
    }

    public static func handleEntriesFailure(
        state: inout SessionState,
        since: String?,
        error: String?
    ) -> [SessionEffect] {
        if since != nil, !state.historyOversizeBlocked {
            return [.reconcileEntries(generation: state.generation, sinceEntryId: nil)]
        }
        state.isReconcilingHistory = false
        state.reconciliationStartedRevision = nil
        state.lastError = error ?? "Failed to load session entries"
        return []
    }

    public static func handleEntriesOversize(state: inout SessionState) {
        state.historyTruncated = true
        state.historyOversizeBlocked = true
        state.isReconcilingHistory = false
        state.pendingReconciliationCommandId = nil
        state.reconciliationStartedRevision = nil
        state.needsDeferredReconciliation = false
    }

    public static func reconcileSessionIdentity(
        state: inout SessionState,
        rpcState: RPCSessionState
    ) -> [SessionEffect] {
        let newFileURL = rpcState.sessionFile.map { URL(fileURLWithPath: $0) }
        let idChanged = state.sessionId != nil && state.sessionId != rpcState.sessionId
        let fileChanged = state.sessionFile != nil && newFileURL != nil && state.sessionFile != newFileURL

        if idChanged || fileChanged {
            state.sessionId = rpcState.sessionId
            state.sessionFile = newFileURL
            state.sessionName = rpcState.sessionName
            state.isEphemeral = (newFileURL == nil)

            state.entriesById.removeAll()
            state.authoritativeRows.removeAll()
            state.streamingOverlay.clear()
            state.lastAppendedEntryId = nil
            state.activeLeafId = nil
            state.tools.removeAll()
            state.queue = QueueState()
            state.blockingDialogs.removeAll()
            state.historyTruncated = false
            state.historyOversizeBlocked = false
            state.isReconcilingHistory = false
            state.pendingReconciliationCommandId = nil
            state.reconciliationStartedRevision = nil
            state.needsDeferredReconciliation = false
            state.lastError = nil

            var effects: [SessionEffect] = [
                .invalidateAndRehydrate(
                    generation: state.generation,
                    newSessionId: rpcState.sessionId,
                    newSessionFile: newFileURL
                )
            ]
            if !state.historyOversizeBlocked {
                state.isReconcilingHistory = true
                state.reconciliationStartedRevision = state.activityRevision
                effects.append(.reconcileEntries(generation: state.generation, sinceEntryId: nil))
            }
            return effects
        }

        state.sessionId = rpcState.sessionId
        state.sessionFile = newFileURL
        state.sessionName = rpcState.sessionName
        state.isEphemeral = (newFileURL == nil)
        return []
    }
}
