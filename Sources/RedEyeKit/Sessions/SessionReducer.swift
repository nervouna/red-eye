import Foundation

public enum SessionAction: Equatable, Sendable {
    case submit(message: String, images: [PiImageContent] = [], streamingBehavior: StreamingBehavior? = nil, commandId: String)
    case steer(message: String, images: [PiImageContent] = [], commandId: String)
    case followUp(message: String, images: [PiImageContent] = [], commandId: String)
    case updateDraft(String)
    case resolveRecoveredQueue(restore: Bool)
    case dismissPrefill(accept: Bool)
    case stopRun(clearQueueCommandId: String, abortCommandId: String)
    case answerDialog(generation: WorkerGeneration, requestId: String, response: ExtensionUIResponse)
    case dialogTimedOut(generation: WorkerGeneration, requestId: String)
    case toggleToolExpanded(toolCallId: String)
    case runDirectShell(command: String, excludeFromContext: Bool, commandId: String)
    case abortDirectShell(commandId: String)
    case dismissError

    case workerStarting(generation: WorkerGeneration)
    case workerReady(generation: WorkerGeneration)
    case workerStopping(generation: WorkerGeneration)
    case workerClosed(generation: WorkerGeneration)
    case workerUnexpectedExit(generation: WorkerGeneration, reason: String)
    case workerFailed(generation: WorkerGeneration, error: String)

    case rpcEvent(generation: WorkerGeneration, event: PiRPCEvent)
    case extensionUIRequest(generation: WorkerGeneration, request: ExtensionUIRequest)
    case commandResponse(generation: WorkerGeneration, command: PiRPCCommand, commandId: String, response: PiRPCResponse)
    case commandLost(generation: WorkerGeneration, commandId: String, reason: String)
    case reconciliationCommandSent(generation: WorkerGeneration, commandId: String)
    case entriesOversize(generation: WorkerGeneration)
}

public enum SessionEffect: Equatable, Sendable {
    case sendCommand(generation: WorkerGeneration, id: String, command: PiRPCCommand)
    case sendExtensionUIResponse(generation: WorkerGeneration, response: ExtensionUIResponse)
    case scheduleDialogTimeout(generation: WorkerGeneration, requestId: String, timeoutSeconds: Double)
    case cancelDialogTimeout(generation: WorkerGeneration, requestId: String)
    case reconcileEntries(generation: WorkerGeneration, sinceEntryId: String?)
    case refreshSessionState(generation: WorkerGeneration)
    case invalidateAndRehydrate(generation: WorkerGeneration, newSessionId: String, newSessionFile: URL?)
}

public enum SessionReducer {
    public static func reduce(
        state: inout SessionState,
        action: SessionAction
    ) -> [SessionEffect] {
        switch action {
        case let .submit(message, images, streamingBehavior, commandId):
            return handleSend(
                state: &state,
                command: .prompt(
                    message: message,
                    images: images.isEmpty ? nil : images,
                    streamingBehavior: streamingBehavior
                ),
                commandId: commandId
            )

        case let .steer(message, images, commandId):
            return handleSend(
                state: &state,
                command: .steer(message: message, images: images.isEmpty ? nil : images),
                commandId: commandId
            )

        case let .followUp(message, images, commandId):
            return handleSend(
                state: &state,
                command: .followUp(message: message, images: images.isEmpty ? nil : images),
                commandId: commandId
            )

        case let .updateDraft(text):
            state.draftText = text
            return []

        case let .resolveRecoveredQueue(restore):
            guard !state.queue.recoveredQueueText.isEmpty else { return [] }
            if restore {
                let recovered = state.queue.recoveredQueueText.joined(separator: "\n\n")
                if state.draftText.isEmpty { state.draftText = recovered }
                else { state.draftText += "\n\n" + recovered }
            }
            state.queue.recoveredQueueText.removeAll()
            return []

        case let .dismissPrefill(accept):
            if accept, let prefill = state.pendingPrefill {
                state.draftText = prefill
            }
            state.pendingPrefill = nil
            return []

        case let .stopRun(clearQueueCommandId, abortCommandId):
            guard state.workerPhase != .closed && state.workerPhase != .dormant else {
                return []
            }
            state.stopRunState = .clearingQueue(
                clearQueueCommandId: clearQueueCommandId,
                abortCommandId: abortCommandId
            )
            state.runPhase = .stopping
            return [.sendCommand(generation: state.generation, id: clearQueueCommandId, command: .clearQueue)]

        case let .answerDialog(generation, requestId, response):
            guard generation == state.generation else {
                return []
            }
            guard let index = state.blockingDialogs.firstIndex(where: {
                $0.generation == generation && $0.requestId == requestId
            }) else {
                return []
            }
            let dialog = state.blockingDialogs.remove(at: index)
            var effects: [SessionEffect] = []
            if dialog.timeoutSeconds != nil {
                effects.append(.cancelDialogTimeout(generation: generation, requestId: requestId))
            }
            effects.append(.sendExtensionUIResponse(generation: generation, response: response))
            return effects

        case let .dialogTimedOut(generation, requestId):
            guard generation == state.generation else {
                return []
            }
            guard let index = state.blockingDialogs.firstIndex(where: {
                $0.generation == generation && $0.requestId == requestId
            }) else {
                return []
            }
            state.blockingDialogs.remove(at: index)
            return [
                .sendExtensionUIResponse(generation: generation, response: .cancelled(id: requestId))
            ]

        case let .toggleToolExpanded(toolCallId):
            state.tools[toolCallId]?.isExpanded.toggle()
            return []

        case let .runDirectShell(command, excludeFromContext, commandId):
            guard state.stopRunState == .idle else {
                return []
            }
            if state.directShellCommandId != nil {
                state.submission = .rejected("A shell command is already running.")
                return []
            }
            state.directShellCommandId = commandId
            state.directShellOutput = ""
            return [
                .sendCommand(
                    generation: state.generation,
                    id: commandId,
                    command: .bash(command: command, excludeFromContext: excludeFromContext)
                )
            ]

        case let .abortDirectShell(commandId):
            guard state.directShellCommandId != nil else {
                return []
            }
            return [.sendCommand(generation: state.generation, id: commandId, command: .abortBash)]

        case .dismissError:
            state.lastError = nil
            if case .rejected = state.submission {
                state.submission = .idle
            }
            if case .unknownOutcome = state.submission {
                state.submission = .idle
            }
            if case .interrupted = state.runPhase {
                state.runPhase = .idle
            }
            return []

        case let .workerStarting(generation):
            if generation != state.generation {
                endWorkerActivity(state: &state, reason: "Worker replaced")
            } else {
                resetWorkerRequests(state: &state)
            }
            state.generation = generation
            state.workerPhase = .starting
            return []

        case let .workerReady(generation):
            guard generation == state.generation else { return [] }
            state.workerPhase = .ready
            return []

        case let .workerStopping(generation):
            guard generation == state.generation else { return [] }
            state.workerPhase = .stopping
            return []

        case let .workerClosed(generation):
            guard generation == state.generation else { return [] }
            state.workerPhase = .closed
            endWorkerActivity(state: &state, reason: "Worker closed")
            return []

        case let .workerUnexpectedExit(generation, reason), let .workerFailed(generation, reason):
            guard generation == state.generation else { return [] }
            state.workerPhase = .failed(reason)
            state.lastError = reason
            endWorkerActivity(state: &state, reason: reason)
            return []

        case let .rpcEvent(generation, event):
            guard generation == state.generation else { return [] }
            return handleRPCEvent(state: &state, event: event)

        case let .extensionUIRequest(generation, request):
            guard generation == state.generation else { return [] }
            return handleExtensionUIRequest(state: &state, generation: generation, request: request)

        case let .commandResponse(generation, command, commandId, response):
            guard generation == state.generation else { return [] }
            return handleCommandResponse(
                state: &state,
                command: command,
                commandId: commandId,
                response: response
            )

        case let .commandLost(generation, commandId, reason):
            guard generation == state.generation else { return [] }
            if state.pendingSubmissionCommandIds.remove(commandId) != nil {
                state.submission = .unknownOutcome(reason)
            }
            if state.directShellCommandId == commandId {
                state.directShellCommandId = nil
                state.lastError = reason
            }
            if state.pendingReconciliationCommandId == commandId {
                state.pendingReconciliationCommandId = nil
                state.isReconcilingHistory = false
                state.reconciliationStartedRevision = nil
                state.needsDeferredReconciliation = true
                state.lastError = reason
            }
            switch state.stopRunState {
            case let .clearingQueue(clearQueueCommandId, _) where clearQueueCommandId == commandId:
                state.stopRunState = .idle
                if state.runPhase == .stopping {
                    state.runPhase = .interrupted(reason)
                }
                state.submission = .unknownOutcome(reason)
                state.lastError = reason
            case let .aborting(abortCommandId) where abortCommandId == commandId:
                state.stopRunState = .idle
                if state.runPhase == .stopping {
                    state.runPhase = .interrupted(reason)
                }
                state.submission = .unknownOutcome(reason)
                state.lastError = reason
            case .idle, .clearingQueue, .aborting:
                break
            }
            return []

        case let .reconciliationCommandSent(generation, commandId):
            guard generation == state.generation else { return [] }
            if state.isReconcilingHistory {
                state.pendingReconciliationCommandId = commandId
            }
            return []

        case let .entriesOversize(generation):
            guard generation == state.generation else { return [] }
            SessionReconciler.handleEntriesOversize(state: &state)
            return []
        }
    }

    private static func resetWorkerRequests(state: inout SessionState) {
        state.blockingDialogs.removeAll()
        state.stopRunState = .idle
        state.isReconcilingHistory = false
        state.pendingReconciliationCommandId = nil
        state.reconciliationStartedRevision = nil
        state.needsDeferredReconciliation = false
    }

    private static func endWorkerActivity(state: inout SessionState, reason: String) {
        resetWorkerRequests(state: &state)
        if !state.pendingSubmissionCommandIds.isEmpty {
            state.pendingSubmissionCommandIds.removeAll()
            state.submission = .unknownOutcome(reason)
        }
        switch state.runPhase {
        case .working, .retrying, .compacting, .stopping:
            state.runPhase = .interrupted(reason)
        case .idle, .interrupted:
            break
        }
        for (id, tool) in state.tools where tool.isActive {
            state.tools[id]?.isActive = false
        }
        state.queue.recoveredQueueText.append(contentsOf: state.queue.steering)
        state.queue.recoveredQueueText.append(contentsOf: state.queue.followUp)
        state.queue.steering.removeAll()
        state.queue.followUp.removeAll()
        state.directShellCommandId = nil
    }

    private static func handleSend(
        state: inout SessionState,
        command: PiRPCCommand,
        commandId: String
    ) -> [SessionEffect] {
        guard state.stopRunState == .idle else {
            return []
        }
        guard !state.isReconcilingHistory else {
            return []
        }
        guard state.workerPhase != .stopping && state.workerPhase != .closed else {
            return []
        }
        state.pendingSubmissionCommandIds.insert(commandId)
        state.submission = .sending(commandId: commandId)
        return [.sendCommand(generation: state.generation, id: commandId, command: command)]
    }

    private static func handleRPCEvent(
        state: inout SessionState,
        event: PiRPCEvent
    ) -> [SessionEffect] {
        switch event {
        case .agentStart:
            state.activityRevision &+= 1
            state.runPhase = .working
            state.lastError = nil
            return []

        case .agentEnd:
            return []

        case let .agentSettled(aborted):
            state.runPhase = .idle
            state.stopRunState = .idle
            if aborted && state.lastError == nil {
                state.lastError = "Run aborted"
            }
            var effects: [SessionEffect] = []
            if !state.historyOversizeBlocked {
                state.isReconcilingHistory = true
                state.reconciliationStartedRevision = state.activityRevision
                state.needsDeferredReconciliation = false
                effects.append(.reconcileEntries(generation: state.generation, sinceEntryId: state.lastAppendedEntryId))
            }
            effects.append(.refreshSessionState(generation: state.generation))
            return effects

        case .turnStart:
            state.activityRevision &+= 1
            if state.runPhase == .idle {
                state.runPhase = .working
            }
            return []

        case .turnEnd:
            return []

        case let .messageStart(message):
            state.activityRevision &+= 1
            state.streamingOverlay.startMessage(generation: state.generation, message: message)
            return []

        case let .messageUpdate(payload):
            state.activityRevision &+= 1
            state.streamingOverlay.applyAssistantUpdate(
                generation: state.generation,
                event: payload.assistantMessageEvent
            )
            return []

        case let .messageEnd(message):
            state.activityRevision &+= 1
            state.streamingOverlay.endMessage(generation: state.generation, message: message)
            return []

        case let .toolExecutionStart(toolCallId, toolName, args, parentToolCallId):
            state.activityRevision &+= 1
            let argsSummary = TimelineMessageParser.stringifyJSON(args) ?? ""
            let arguments: JSONValue? = args.isNull ? nil : args
            let existing = state.tools[toolCallId]
            let sequence = existing?.sequence ?? allocateToolSequence(in: &state)
            state.tools[toolCallId] = ToolCallItem(
                toolCallId: toolCallId,
                parentToolCallId: parentToolCallId,
                toolName: toolName,
                argsSummary: argsSummary,
                output: "",
                isError: false,
                isActive: true,
                durationMs: nil,
                isExpanded: existing?.isExpanded ?? false,
                arguments: arguments,
                sequence: sequence
            )
            return []

        case let .toolExecutionUpdate(toolCallId, toolName, args, partialResult, parentToolCallId):
            state.activityRevision &+= 1
            let output = TimelineMessageParser.stringifyJSON(partialResult) ?? ""
            if var existing = state.tools[toolCallId] {
                existing.output = output
                existing.isActive = true
                state.tools[toolCallId] = existing
            } else {
                let sequence = allocateToolSequence(in: &state)
                state.tools[toolCallId] = ToolCallItem(
                    toolCallId: toolCallId,
                    parentToolCallId: parentToolCallId,
                    toolName: toolName,
                    argsSummary: TimelineMessageParser.stringifyJSON(args) ?? "",
                    output: output,
                    isError: false,
                    isActive: true,
                    durationMs: nil,
                    isExpanded: false,
                    arguments: args.isNull ? nil : args,
                    sequence: sequence
                )
            }
            return []

        case let .toolExecutionEnd(toolCallId, toolName, result, isError, durationMs, parentToolCallId):
            state.activityRevision &+= 1
            let output = TimelineMessageParser.stringifyJSON(result) ?? ""
            if var existing = state.tools[toolCallId] {
                existing.output = output
                existing.isError = isError
                existing.isActive = false
                existing.durationMs = durationMs
                state.tools[toolCallId] = existing
            } else {
                let sequence = allocateToolSequence(in: &state)
                state.tools[toolCallId] = ToolCallItem(
                    toolCallId: toolCallId,
                    parentToolCallId: parentToolCallId,
                    toolName: toolName,
                    argsSummary: "",
                    output: output,
                    isError: isError,
                    isActive: false,
                    durationMs: durationMs,
                    isExpanded: false,
                    arguments: nil,
                    sequence: sequence
                )
            }
            return []

        case let .queueUpdate(steering, followUp):
            state.queue.steering = steering
            state.queue.followUp = followUp
            return []

        case .entryAppended:
            if state.workerPhase == .ready,
               state.runPhase == .idle,
               !state.isReconcilingHistory,
               !state.historyTruncated,
               !state.historyOversizeBlocked {
                state.isReconcilingHistory = true
                state.reconciliationStartedRevision = state.activityRevision
                state.needsDeferredReconciliation = false
                return [.reconcileEntries(generation: state.generation, sinceEntryId: state.lastAppendedEntryId)]
            }
            state.needsDeferredReconciliation = true
            return []

        case let .sessionInfoChanged(name):
            state.sessionName = name
            return []

        case let .thinkingLevelChanged(level):
            state.thinkingLevel = level
            return []

        case let .compactionStart(reason):
            state.activityRevision &+= 1
            state.runPhase = .compacting(reason: reason.rawValue)
            return []

        case let .compactionEnd(_, _, aborted, willRetry, errorMessage):
            if willRetry {
                return []
            }
            if aborted {
                state.runPhase = .idle
                state.lastError = errorMessage ?? "Compaction aborted"
            } else if let errorMessage, !errorMessage.isEmpty {
                state.runPhase = .idle
                state.lastError = errorMessage
            } else if case .compacting = state.runPhase {
                state.runPhase = .idle
            }
            return []

        case let .autoRetryStart(attempt, maxAttempts, delayMs, errorMessage):
            state.activityRevision &+= 1
            state.runPhase = .retrying(
                attempt: attempt,
                maxAttempts: maxAttempts,
                delayMs: Int(delayMs),
                error: errorMessage
            )
            return []

        case let .autoRetryEnd(success, _, finalError):
            if success {
                if case .retrying = state.runPhase {
                    state.runPhase = .working
                }
            } else {
                state.runPhase = .idle
                state.lastError = finalError ?? "Auto-retry failed"
            }
            return []

        case let .summarizationRetryScheduled(attempt, maxAttempts, delayMs, errorMessage):
            state.runPhase = .retrying(
                attempt: attempt,
                maxAttempts: maxAttempts,
                delayMs: Int(delayMs),
                error: errorMessage
            )
            return []

        case let .summarizationRetryAttemptStart(source):
            state.activityRevision &+= 1
            switch source {
            case .branchSummary:
                break
            case let .compaction(reason):
                if case .idle = state.runPhase {
                    state.runPhase = .compacting(reason: reason.rawValue)
                }
            }
            return []

        case .summarizationRetryFinished:
            if case .retrying = state.runPhase {
                state.runPhase = .idle
            }
            return []

        case let .bashExecutionUpdate(id, delta):
            if id == nil || id == state.directShellCommandId {
                state.directShellOutput.append(delta)
            }
            return []

        case let .extensionError(_, _, error):
            state.lastError = error
            return []
        }
    }

    private static func allocateToolSequence(in state: inout SessionState) -> UInt64 {
        let sequence = state.nextToolSequence
        state.nextToolSequence &+= 1
        return sequence
    }

    private static func handleExtensionUIRequest(
        state: inout SessionState,
        generation: WorkerGeneration,
        request: ExtensionUIRequest
    ) -> [SessionEffect] {
        switch request {
        case .select, .confirm, .input, .editor:
            let dialog = PendingExtensionDialog(generation: generation, request: request)
            if !state.blockingDialogs.contains(where: { $0.id == dialog.id }) {
                state.blockingDialogs.append(dialog)
            }
            if let timeout = dialog.timeoutSeconds, timeout > 0 {
                return [
                    .scheduleDialogTimeout(
                        generation: generation,
                        requestId: request.id,
                        timeoutSeconds: timeout
                    )
                ]
            }
            return []

        case let .notify(id, message, notifyType):
            state.notices.append(ExtensionNotice(id: id, message: message, notifyType: notifyType))
            return []

        case let .setStatus(_, statusKey, statusText):
            if let statusText, !statusText.isEmpty {
                state.statuses[statusKey] = statusText
            } else {
                state.statuses.removeValue(forKey: statusKey)
            }
            return []

        case let .setWidget(_, widgetKey, widgetLines, widgetPlacement):
            let placement = widgetPlacement ?? .aboveEditor
            switch placement {
            case .aboveEditor:
                if let widgetLines {
                    state.widgetsAbove[widgetKey] = widgetLines
                } else {
                    state.widgetsAbove.removeValue(forKey: widgetKey)
                }
            case .belowEditor:
                if let widgetLines {
                    state.widgetsBelow[widgetKey] = widgetLines
                } else {
                    state.widgetsBelow.removeValue(forKey: widgetKey)
                }
            }
            return []

        case let .setTitle(_, title):
            state.temporaryTitle = title.isEmpty ? nil : title
            return []

        case let .setEditorText(_, text):
            if state.draftText.isEmpty {
                state.draftText = text
                state.pendingPrefill = nil
            } else {
                state.pendingPrefill = text
            }
            return []
        }
    }

    private static func handleSubmissionResponse(
        state: inout SessionState,
        command: PiRPCCommand,
        commandId: String,
        response: PiRPCResponse
    ) -> [SessionEffect] {
        guard state.pendingSubmissionCommandIds.remove(commandId) != nil else { return [] }
        let isLatest = state.submission == .sending(commandId: commandId)
        if !response.success {
            if isLatest {
                let fallback: String
                if case .prompt = command {
                    fallback = "Prompt rejected"
                } else {
                    fallback = "Queued input rejected"
                }
                state.submission = .rejected(response.error ?? fallback)
            }
            return []
        }

        let acceptance: PromptAcceptanceKind?
        if case .prompt = command {
            acceptance = (try? response.decodePromptDisposition()).map(PromptAcceptanceKind.init(disposition:))
        } else {
            acceptance = (try? response.decodeQueuedInputDisposition()).map(PromptAcceptanceKind.init(disposition:))
        }
        if isLatest {
            if let acceptance {
                state.submission = .accepted(acceptance)
            } else {
                state.submission = .unknownOutcome("Invalid submission receipt")
            }
        }
        if acceptance == .handled {
            return [.refreshSessionState(generation: state.generation)]
        }
        return []
    }

    private static func handleCommandResponse(
        state: inout SessionState,
        command: PiRPCCommand,
        commandId: String,
        response: PiRPCResponse
    ) -> [SessionEffect] {
        switch command {
        case .prompt, .steer, .followUp:
            return handleSubmissionResponse(state: &state, command: command, commandId: commandId, response: response)

        case .clearQueue:
            if response.success, let cleared = try? response.decodeClearQueue() {
                state.queue.recoveredQueueText.append(contentsOf: cleared.steering)
                state.queue.recoveredQueueText.append(contentsOf: cleared.followUp)
                state.queue.steering.removeAll()
                state.queue.followUp.removeAll()
            } else if !response.success {
                state.lastError = "Failed to clear queue: \(response.error ?? "Unknown error")"
            }
            if case let .clearingQueue(_, abortCommandId) = state.stopRunState {
                state.stopRunState = .aborting(abortCommandId: abortCommandId)
                return [.sendCommand(generation: state.generation, id: abortCommandId, command: .abort)]
            }
            return []

        case .abort:
            state.stopRunState = .idle
            if response.success {
                if state.runPhase == .stopping {
                    state.runPhase = .idle
                }
            } else {
                state.lastError = response.error ?? "Abort failed"
            }
            return []

        case .getState:
            guard response.success, let rpcState = try? response.decodeSessionState() else {
                if !response.success {
                    state.lastError = response.error ?? "Failed to read session state"
                }
                return []
            }
            state.thinkingLevel = rpcState.thinkingLevel
            state.steeringMode = rpcState.steeringMode
            state.followUpMode = rpcState.followUpMode
            state.autoCompactionEnabled = rpcState.autoCompactionEnabled
            if state.workerPhase == .starting {
                state.workerPhase = .ready
            }
            var effects = SessionReconciler.reconcileSessionIdentity(state: &state, rpcState: rpcState)
            if state.needsDeferredReconciliation,
               state.workerPhase == .ready,
               state.runPhase == .idle,
               !state.isReconcilingHistory,
               !state.historyTruncated,
               !state.historyOversizeBlocked {
                state.isReconcilingHistory = true
                state.reconciliationStartedRevision = state.activityRevision
                state.needsDeferredReconciliation = false
                effects.append(.reconcileEntries(generation: state.generation, sinceEntryId: state.lastAppendedEntryId))
            }
            return effects

        case let .getEntries(since):
            state.pendingReconciliationCommandId = nil
            if response.success, let result = try? response.decodeEntries() {
                if let startedRevision = state.reconciliationStartedRevision,
                   state.activityRevision != startedRevision {
                    state.isReconcilingHistory = false
                    state.reconciliationStartedRevision = nil
                    state.needsDeferredReconciliation = true
                    return []
                }
                let applied = SessionReconciler.applyEntriesResult(
                    state: &state,
                    result: result,
                    wasIncremental: since != nil
                )
                if !applied, since != nil, !state.historyOversizeBlocked {
                    return [.reconcileEntries(generation: state.generation, sinceEntryId: nil)]
                }
                state.isReconcilingHistory = false
                state.reconciliationStartedRevision = nil
                state.needsDeferredReconciliation = false
                return []
            }
            return SessionReconciler.handleEntriesFailure(
                state: &state,
                since: since,
                error: response.error
            )

        case .bash:
            if state.directShellCommandId == commandId {
                state.directShellCommandId = nil
            }
            if !response.success {
                state.lastError = response.error ?? "Shell command failed"
            }
            return []

        case .abortBash:
            if response.success {
                state.directShellCommandId = nil
            } else {
                state.lastError = response.error ?? "Failed to abort shell command"
            }
            return []

        case let .setSessionName(name):
            if response.success {
                state.sessionName = name
            }
            return []

        case let .setThinkingLevel(level):
            if response.success {
                state.thinkingLevel = level
            }
            return []

        case let .setSteeringMode(mode):
            if response.success {
                state.steeringMode = mode
            }
            return []

        case let .setFollowUpMode(mode):
            if response.success {
                state.followUpMode = mode
            }
            return []

        case let .setAutoCompaction(enabled):
            if response.success {
                state.autoCompactionEnabled = enabled
            }
            return []

        case .fork:
            if response.success {
                if let forkResult = try? response.decodeForkResult() {
                    if forkResult.cancelled {
                        return []
                    }
                    if !forkResult.text.isEmpty {
                        if state.draftText.isEmpty {
                            state.draftText = forkResult.text
                            state.pendingPrefill = nil
                        } else {
                            state.pendingPrefill = forkResult.text
                        }
                    }
                } else if let cancelled = try? response.decodeCancelled(), cancelled {
                    return []
                }
                return [.refreshSessionState(generation: state.generation)]
            } else {
                state.lastError = response.error ?? "Session operation failed"
                return []
            }

        case .newSession, .switchSession, .clone:
            if response.success {
                if let cancelled = try? response.decodeCancelled(), cancelled {
                    return []
                }
                return [.refreshSessionState(generation: state.generation)]
            } else {
                state.lastError = response.error ?? "Session operation failed"
                return []
            }

        default:
            return []
        }
    }
}
