import Foundation

public enum WorkerPhase: Equatable, Hashable, Sendable {
    case dormant
    case starting
    case ready
    case stopping
    case closed
    case failed(String)
}

public enum RunPhase: Equatable, Hashable, Sendable {
    case idle
    case working
    case retrying(attempt: Int, maxAttempts: Int?, delayMs: Int?, error: String?)
    case compacting(reason: String?)
    case stopping
    case interrupted(String)
}

public enum PromptAcceptanceKind: String, Equatable, Hashable, Sendable {
    case started
    case queued
    case handled

    public init(disposition: PromptDisposition) {
        switch disposition {
        case .started: self = .started
        case .queued: self = .queued
        case .handled: self = .handled
        }
    }

    public init(disposition: QueuedInputDisposition) {
        switch disposition {
        case .queued: self = .queued
        case .handled: self = .handled
        }
    }
}

public enum SubmissionState: Equatable, Hashable, Sendable {
    case idle
    case sending(commandId: String)
    case rejected(String)
    case accepted(PromptAcceptanceKind)
    case unknownOutcome(String)
}

public struct QueueState: Equatable, Hashable, Sendable {
    public var steering: [String]
    public var followUp: [String]
    public var recoveredQueueText: [String]
    public var localUnsentDuringCompaction: [String]

    public init(
        steering: [String] = [],
        followUp: [String] = [],
        recoveredQueueText: [String] = [],
        localUnsentDuringCompaction: [String] = []
    ) {
        self.steering = steering
        self.followUp = followUp
        self.recoveredQueueText = recoveredQueueText
        self.localUnsentDuringCompaction = localUnsentDuringCompaction
    }
}

public struct ToolCallItem: Identifiable, Equatable, Hashable, Sendable {
    public let toolCallId: String
    public let parentToolCallId: String?
    public let toolName: String
    public var argsSummary: String
    public var output: String
    public var isError: Bool
    public var isActive: Bool
    public var durationMs: Double?
    public var isExpanded: Bool
    public var arguments: JSONValue?
    public var sequence: UInt64

    public var id: String { toolCallId }

    public init(
        toolCallId: String,
        parentToolCallId: String? = nil,
        toolName: String,
        argsSummary: String = "",
        output: String = "",
        isError: Bool = false,
        isActive: Bool = true,
        durationMs: Double? = nil,
        isExpanded: Bool = false,
        arguments: JSONValue? = nil,
        sequence: UInt64 = 0
    ) {
        self.toolCallId = toolCallId
        self.parentToolCallId = parentToolCallId
        self.toolName = toolName
        self.argsSummary = argsSummary
        self.output = output
        self.isError = isError
        self.isActive = isActive
        self.durationMs = durationMs
        self.isExpanded = isExpanded
        self.arguments = arguments
        self.sequence = sequence
    }
}

public struct PendingExtensionDialog: Identifiable, Equatable, Hashable, Sendable {
    public struct Key: Hashable, Equatable, Sendable {
        public let generation: WorkerGeneration
        public let requestId: String

        public init(generation: WorkerGeneration, requestId: String) {
            self.generation = generation
            self.requestId = requestId
        }
    }

    public let generation: WorkerGeneration
    public let request: ExtensionUIRequest

    public var requestId: String { request.id }
    public var id: Key { Key(generation: generation, requestId: request.id) }

    public var timeoutSeconds: Double? {
        switch request {
        case let .select(_, _, _, timeout),
             let .confirm(_, _, _, timeout),
             let .input(_, _, _, timeout):
            timeout
        case .editor, .notify, .setStatus, .setWidget, .setTitle, .setEditorText:
            nil
        }
    }

    public init(generation: WorkerGeneration, request: ExtensionUIRequest) {
        self.generation = generation
        self.request = request
    }
}

public struct ExtensionNotice: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let message: String
    public let notifyType: ExtensionUINotifyType?

    public init(id: String, message: String, notifyType: ExtensionUINotifyType? = nil) {
        self.id = id
        self.message = message
        self.notifyType = notifyType
    }
}

public enum StopRunState: Equatable, Hashable, Sendable {
    case idle
    case clearingQueue(clearQueueCommandId: String, abortCommandId: String)
    case aborting(abortCommandId: String)
}

public enum ConversationStatus: String, Equatable, Hashable, Sendable, CaseIterable, Comparable {
    case needsInput
    case interrupted
    case working
    case ready
    case draft
    case saved

    public var precedenceRank: Int {
        switch self {
        case .needsInput: 0
        case .interrupted: 1
        case .working: 2
        case .ready: 3
        case .draft: 4
        case .saved: 5
        }
    }

    public static func < (lhs: ConversationStatus, rhs: ConversationStatus) -> Bool {
        lhs.precedenceRank < rhs.precedenceRank
    }
}

public struct SessionState: Equatable, Sendable {
    public let handle: SessionHandle
    public var generation: WorkerGeneration
    public var sessionId: String?
    public var sessionFile: URL?
    public var workingDirectory: URL?
    public var sessionName: String?
    public var isEphemeral: Bool

    public var workerPhase: WorkerPhase
    public var runPhase: RunPhase
    public var submission: SubmissionState
    var pendingSubmissionCommandIds: Set<String> = []
    public var queue: QueueState
    public var tools: [String: ToolCallItem]
    public var nextToolSequence: UInt64

    public var blockingDialogs: [PendingExtensionDialog]
    public var notices: [ExtensionNotice]
    public var statuses: [String: String]
    public var widgetsAbove: [String: [String]]
    public var widgetsBelow: [String: [String]]
    public var temporaryTitle: String?
    public var pendingPrefill: String?

    public var draftText: String
    public var thinkingLevel: ThinkingLevel?
    public var steeringMode: QueueDeliveryMode
    public var followUpMode: QueueDeliveryMode
    public var autoCompactionEnabled: Bool

    public var entriesById: [String: JSONValue]
    public var authoritativeRows: [TimelineRow]
    public var streamingOverlay: StreamingOverlay
    public var lastAppendedEntryId: String?
    public var activeLeafId: String?
    public var historyTruncated: Bool
    public var historyOversizeBlocked: Bool
    public var isReconcilingHistory: Bool
    public var pendingReconciliationCommandId: String?
    public var activityRevision: UInt64
    public var reconciliationStartedRevision: UInt64?
    public var needsDeferredReconciliation: Bool

    public var lastError: String?
    public var directShellCommandId: String?
    public var directShellOutput: String
    public var stopRunState: StopRunState

    public init(
        handle: SessionHandle = SessionHandle(),
        generation: WorkerGeneration = .initial,
        sessionId: String? = nil,
        sessionFile: URL? = nil,
        workingDirectory: URL? = nil,
        sessionName: String? = nil,
        isEphemeral: Bool = false,
        workerPhase: WorkerPhase = .dormant,
        runPhase: RunPhase = .idle,
        submission: SubmissionState = .idle,
        queue: QueueState = QueueState(),
        tools: [String: ToolCallItem] = [:],
        nextToolSequence: UInt64 = 0,
        blockingDialogs: [PendingExtensionDialog] = [],
        notices: [ExtensionNotice] = [],
        statuses: [String: String] = [:],
        widgetsAbove: [String: [String]] = [:],
        widgetsBelow: [String: [String]] = [:],
        temporaryTitle: String? = nil,
        pendingPrefill: String? = nil,
        draftText: String = "",
        thinkingLevel: ThinkingLevel? = nil,
        steeringMode: QueueDeliveryMode = .oneAtATime,
        followUpMode: QueueDeliveryMode = .oneAtATime,
        autoCompactionEnabled: Bool = true,
        entriesById: [String: JSONValue] = [:],
        authoritativeRows: [TimelineRow] = [],
        streamingOverlay: StreamingOverlay = StreamingOverlay(),
        lastAppendedEntryId: String? = nil,
        activeLeafId: String? = nil,
        historyTruncated: Bool = false,
        historyOversizeBlocked: Bool = false,
        isReconcilingHistory: Bool = false,
        pendingReconciliationCommandId: String? = nil,
        activityRevision: UInt64 = 0,
        reconciliationStartedRevision: UInt64? = nil,
        needsDeferredReconciliation: Bool = false,
        lastError: String? = nil,
        directShellCommandId: String? = nil,
        directShellOutput: String = "",
        stopRunState: StopRunState = .idle
    ) {
        self.handle = handle
        self.generation = generation
        self.sessionId = sessionId
        self.sessionFile = sessionFile
        self.workingDirectory = workingDirectory
        self.sessionName = sessionName
        self.isEphemeral = isEphemeral
        self.workerPhase = workerPhase
        self.runPhase = runPhase
        self.submission = submission
        if case let .sending(commandId) = submission {
            pendingSubmissionCommandIds.insert(commandId)
        }
        self.queue = queue
        self.tools = tools
        self.nextToolSequence = nextToolSequence
        self.blockingDialogs = blockingDialogs
        self.notices = notices
        self.statuses = statuses
        self.widgetsAbove = widgetsAbove
        self.widgetsBelow = widgetsBelow
        self.temporaryTitle = temporaryTitle
        self.pendingPrefill = pendingPrefill
        self.draftText = draftText
        self.thinkingLevel = thinkingLevel
        self.steeringMode = steeringMode
        self.followUpMode = followUpMode
        self.autoCompactionEnabled = autoCompactionEnabled
        self.entriesById = entriesById
        self.authoritativeRows = authoritativeRows
        self.streamingOverlay = streamingOverlay
        self.lastAppendedEntryId = lastAppendedEntryId
        self.activeLeafId = activeLeafId
        self.historyTruncated = historyTruncated
        self.historyOversizeBlocked = historyOversizeBlocked
        self.isReconcilingHistory = isReconcilingHistory
        self.pendingReconciliationCommandId = pendingReconciliationCommandId
        self.activityRevision = activityRevision
        self.reconciliationStartedRevision = reconciliationStartedRevision
        self.needsDeferredReconciliation = needsDeferredReconciliation
        self.lastError = lastError
        self.directShellCommandId = directShellCommandId
        self.directShellOutput = directShellOutput
        self.stopRunState = stopRunState
    }

    public var timelineRows: [TimelineRow] {
        authoritativeRows + streamingOverlay.rows
    }

    public var sidebarStatus: ConversationStatus {
        if !blockingDialogs.isEmpty {
            return .needsInput
        }
        if isInterruptedOrErrored {
            return .interrupted
        }
        if isActivelyWorking {
            return .working
        }
        if workerPhase == .ready {
            return .ready
        }
        if sessionFile == nil && sessionId == nil {
            return .draft
        }
        return .saved
    }

    private var isInterruptedOrErrored: Bool {
        if case .interrupted = runPhase { return true }
        if case .unknownOutcome = submission { return true }
        if case .rejected = submission { return true }
        if case .failed = workerPhase { return true }
        if lastError != nil { return true }
        return false
    }

    private var isActivelyWorking: Bool {
        if workerPhase == .starting || workerPhase == .stopping {
            return true
        }
        switch runPhase {
        case .working, .retrying, .compacting, .stopping:
            return true
        case .idle, .interrupted:
            break
        }
        if !pendingSubmissionCommandIds.isEmpty {
            return true
        }
        if !queue.steering.isEmpty || !queue.followUp.isEmpty {
            return true
        }
        if tools.values.contains(where: \.isActive) {
            return true
        }
        if directShellCommandId != nil {
            return true
        }
        return false
    }
}
