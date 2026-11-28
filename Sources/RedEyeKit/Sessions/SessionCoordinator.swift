import Foundation
import Observation

@MainActor
@Observable
public final class SessionCoordinator {
    public typealias WorkerFactory = @MainActor (URL, PiWorkerLaunchOptions.SessionMode) async throws -> any PiRPCWorkerClient

    public private(set) var state: SessionState
    private(set) var controls: SessionControls
    private(set) var transcript: SessionTranscript
    @ObservationIgnored private var live: SessionState
    @ObservationIgnored private let makeWorker: WorkerFactory?
    @ObservationIgnored private var executableURL: URL?
    @ObservationIgnored private var worker: (any PiRPCWorkerClient)?
    @ObservationIgnored private var launch: Task<Void, Never>?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var paint: Task<Void, Never>?
    @ObservationIgnored private var requests: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var timeouts: [PendingExtensionDialog.Key: Task<Void, Never>] = [:]
    @ObservationIgnored private var answeredDialogs: Set<PendingExtensionDialog.Key> = []
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var draftRevision: UInt64 = 0
    @ObservationIgnored private var shellStopPending = false
    @ObservationIgnored private var refreshID: String?
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var oversizeCommandID: String?

    public init(state: SessionState = SessionState(), executableURL: URL? = nil, workerFactory: WorkerFactory? = nil) {
        self.state = state
        controls = SessionControls(state)
        transcript = SessionTranscript(state)
        live = state
        makeWorker = workerFactory
        self.executableURL = executableURL
    }

    private static let resolver = PiExecutableResolver()
    private static var running: [SessionHandle: SessionCoordinator] = [:]
    private static var isQuitting = false

    static var hasOwnedWorkers: Bool { !running.isEmpty }

    static func shutdownOwnedWorkers() async {
        isQuitting = true
        let sessions = Array(running.values)
        await withTaskGroup(of: Void.self) { group in
            for session in sessions {
                group.addTask { await session.shutdown() }
            }
        }
    }

    public var draftText: String {
        get { controls.draftText }
        set { apply(.updateDraft(newValue)) }
    }

    public var isRunActive: Bool { Self.isActive(controls.runPhase) || controls.stopRunState != .idle }
    public var canSubmit: Bool { controls.canSubmit }
    public var canStopRun: Bool { isRunActive && controls.workerPhase == .ready && controls.stopRunState == .idle }

    private static func isActive(_ phase: RunPhase) -> Bool {
        switch phase {
        case .working, .retrying, .compacting, .stopping: true
        case .idle, .interrupted: false
        }
    }

    fileprivate static func canSubmit(_ state: SessionState) -> Bool {
        state.workerPhase != .starting && state.workerPhase != .stopping &&
            state.stopRunState == .idle && state.pendingSubmissionCommandIds.isEmpty &&
            !state.isReconcilingHistory && state.directShellCommandId == nil
    }

    func chooseExecutable(_ url: URL) {
        executableURL = url
    }

    public func chooseWorkspace(_ directory: URL?) {
        guard worker == nil, launch == nil, !closing, live.sessionFile == nil else { return }
        live.workingDirectory = directory?.standardizedFileURL.resolvingSymlinksInPath()
        publish()
    }

    public func submitDraft() {
        guard !closing, Self.canSubmit(live), launch == nil else { return }
        let draft = live.draftText
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if draft.hasPrefix("!") {
            let excluded = draft.hasPrefix("!!")
            let command = String(draft.dropFirst(excluded ? 2 : 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { return }
            submit(.runDirectShell(command: command, excludeFromContext: excluded, commandId: Self.commandID()))
        } else if Self.isActive(live.runPhase) {
            queueFollowUp()
        } else {
            submit(.submit(message: draft, commandId: Self.commandID()))
        }
    }

    public func queueFollowUp() {
        sendDuringRun(behavior: .followUp)
    }

    public func steerNextTurn() {
        sendDuringRun(behavior: .steer)
    }

    private func sendDuringRun(behavior: StreamingBehavior) {
        guard worker != nil, !closing, Self.canSubmit(live), Self.isActive(live.runPhase) else { return }
        let draft = live.draftText
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !draft.hasPrefix("!") else { return }
        apply(.submit(message: draft, streamingBehavior: behavior, commandId: Self.commandID()))
    }

    public func stopRun() {
        guard worker != nil, !closing, live.stopRunState == .idle, Self.isActive(live.runPhase) else { return }
        apply(.stopRun(clearQueueCommandId: Self.commandID(), abortCommandId: Self.commandID()))
    }

    public func runDirectShell(_ command: String, excludeFromContext: Bool) {
        guard worker != nil, !closing, Self.canSubmit(live), !command.isEmpty else { return }
        apply(.runDirectShell(command: command, excludeFromContext: excludeFromContext, commandId: Self.commandID()))
    }

    public func stopDirectShell() {
        guard worker != nil, !closing, live.directShellCommandId != nil, !shellStopPending else { return }
        shellStopPending = true
        apply(.abortDirectShell(commandId: Self.commandID()))
    }

    public func answerDialog(_ key: PendingExtensionDialog.Key, response: ExtensionUIResponse) {
        guard !closing, !answeredDialogs.contains(key),
              let dialog = live.blockingDialogs.first(where: { $0.id == key }) else { return }
        switch (dialog.request, response) {
        case let (.select(_, _, options, _), .value(id, value)):
            guard id == key.requestId, options.contains(value) else { return }
        case let (.input, .value(id, _)), let (.editor, .value(id, _)),
             let (.confirm, .confirmed(id, _)), let (_, .cancelled(id)):
            guard id == key.requestId else { return }
        default:
            return
        }
        answeredDialogs.insert(key)
        apply(.answerDialog(generation: key.generation, requestId: key.requestId, response: response))
    }

    public func cancelDialog(_ key: PendingExtensionDialog.Key) {
        answerDialog(key, response: .cancelled(id: key.requestId))
    }

    public func acceptPrefill(_ accept: Bool) {
        if accept, let prefill = live.pendingPrefill, !live.draftText.isEmpty {
            apply(.updateDraft(live.draftText + "\n" + prefill))
            apply(.dismissPrefill(accept: false))
        } else {
            apply(.dismissPrefill(accept: accept))
        }
    }
    public func dismissError() { apply(.dismissError) }

    public func resumeSavedSession(sessionFile: URL, workingDirectory: URL) {
        guard worker == nil, launch == nil, !closing else { return }
        let canonicalSessionFile = SessionRegistry.canonicalSessionFileURL(sessionFile)
        let canonicalWorkspace = workingDirectory.standardizedFileURL.resolvingSymlinksInPath()
        live.sessionFile = canonicalSessionFile
        live.workingDirectory = canonicalWorkspace
        publish()
        start(in: canonicalWorkspace, mode: .resume(sessionFile: canonicalSessionFile))
    }

    public func copyLastReply() async -> String? {
        guard !closing else { return nil }
        if let worker {
            let generation = live.generation
            let response = try? await worker.send(.getLastAssistantText, timeout: .seconds(5))
            guard generation == live.generation, self.worker?.generation == worker.generation,
                  !closing, let response, response.success else { return nil }
            return try? response.decodeLastAssistantText()
        }
        for row in live.authoritativeRows.reversed() {
            guard case let .assistant(blocks, _, _, _) = row.content else { continue }
            let text = blocks.compactMap { block -> String? in
                guard case let .text(_, text) = block else { return nil }
                return text
            }.joined(separator: "\n")
            if !text.isEmpty { return text }
        }
        return nil
    }

    public func shutdown() async {
        if !closing {
            closing = true
            launch?.cancel()
            cancelDialogTimers()
            apply(.workerStopping(generation: live.generation))
        }
        await launch?.value
        await worker?.shutdown()
        await reader?.value
        for task in Array(requests.values) { await task.value }
        paint?.cancel()
        apply(.workerClosed(generation: live.generation))
        Self.running[live.handle] = nil
        closing = false
    }

    private func submit(_ action: SessionAction) {
        if worker != nil {
            apply(action)
            return
        }
        guard let workspace = live.workingDirectory else {
            live.lastError = "Choose a workspace before sending."
            publish()
            return
        }
        if live.sessionFile != nil {
            live.lastError = "Resume the saved conversation before sending. Your draft has not been sent."
            publish()
            return
        }
        start(in: workspace, mode: .newPersistent, initialAction: action)
    }

    private func start(in directory: URL, mode: PiWorkerLaunchOptions.SessionMode, initialAction: SessionAction? = nil) {
        guard !Self.isQuitting else { return }
        let workspace = directory.standardizedFileURL.resolvingSymlinksInPath()
        let draftAtLaunch = draftRevision
        let pendingGeneration = live.generation.next()
        live.lastError = nil
        apply(.workerStarting(generation: pendingGeneration))
        let factory = makeWorker ?? Self.defaultFactory(executableURL: executableURL)
        Self.running[live.handle] = self
        launch = Task { [weak self] in
            defer {
                if let self {
                    launch = nil
                    if worker == nil { Self.running[live.handle] = nil }
                }
            }
            do {
                let worker = try await factory(workspace, mode)
                guard let self, !Task.isCancelled else {
                    await worker.shutdown()
                    return
                }
                attach(worker, workspace: workspace)
                let response = try await worker.send(.getState, timeout: .seconds(8))
                guard !closing, self.worker?.generation == worker.generation else { return }
                guard response.success, let rpcState = try? response.decodeSessionState() else {
                    throw BindingError.invalidState(response.error)
                }
                if case let .resume(file) = mode {
                    guard let reported = rpcState.sessionFile,
                          URL(fileURLWithPath: reported).resolvingSymlinksInPath() == file.resolvingSymlinksInPath() else {
                        throw BindingError.unexpectedSession
                    }
                }
                receiveHandshake(response, mode: mode, rpcState: rpcState)
                if let initialAction, draftAtLaunch == draftRevision, Self.canSubmit(live) {
                    apply(initialAction)
                }
            } catch {
                guard let self else { return }
                guard !closing, !Task.isCancelled else { return }
                let failedGeneration = live.generation
                if let worker { await worker.shutdown() }
                await reader?.value
                guard live.generation == failedGeneration, !closing else { return }
                apply(.workerFailed(generation: failedGeneration, error: Self.setupMessage(error)))
            }
        }
    }

    private static func defaultFactory(executableURL: URL?) -> WorkerFactory {
        { directory, mode in
            let executable = try await resolver.resolve(executableURL: executableURL)
            try Task.checkCancellation()
            return try PiRPCWorker(options: PiWorkerLaunchOptions(
                executableURL: executable.executableURL,
                workingDirectoryURL: directory,
                sessionMode: mode
            ))
        }
    }

    private func attach(_ worker: any PiRPCWorkerClient, workspace: URL) {
        self.worker = worker
        live.workingDirectory = workspace
        apply(.workerStarting(generation: worker.generation))
        reader = Task { [weak self] in
            for await event in worker.events {
                guard let self else { break }
                if case .terminated = event {
                    for task in Array(requests.values) { await task.value }
                }
                receive(event, from: worker.generation)
            }
            if let self, self.worker?.generation == worker.generation {
                finishWorker(unexpected: !closing, reason: "Pi closed its RPC stream.")
            }
        }
    }

    private func receiveHandshake(_ response: PiRPCResponse, mode: PiWorkerLaunchOptions.SessionMode, rpcState: RPCSessionState) {
        if case .resume = mode {
            resetHistory()
            live.sessionId = nil
            live.sessionFile = nil
        }
        if rpcState.isCompacting {
            live.runPhase = .compacting(reason: nil)
        } else if rpcState.isStreaming {
            live.runPhase = .working
        } else {
            live.runPhase = .idle
        }
        apply(.commandResponse(generation: live.generation, command: .getState, commandId: Self.commandID(), response: response))
        if case .resume = mode { reconcile(since: nil) }
    }

    private func resetHistory() {
        live.entriesById.removeAll()
        live.authoritativeRows.removeAll()
        live.streamingOverlay.clear()
        live.tools.removeAll()
        live.lastAppendedEntryId = nil
        live.activeLeafId = nil
        live.historyTruncated = false
        live.historyOversizeBlocked = false
        live.directShellOutput = ""
    }

    private func receive(_ event: PiRPCWorkerEvent, from workerGeneration: WorkerGeneration) {
        guard worker?.generation == workerGeneration else { return }
        let generation = live.generation
        switch event {
        case let .inbound(.event(event)):
            if case .entryAppended = event { live.activityRevision &+= 1 }
            if case let .bashExecutionUpdate(_, delta) = event {
                guard let id = live.directShellCommandId else { return }
                apply(.rpcEvent(generation: generation, event: .bashExecutionUpdate(id: id, delta: String(delta.suffix(65_536)))), deferredPaint: true)
            } else {
                apply(.rpcEvent(generation: generation, event: event), deferredPaint: event.isDroppable)
            }
        case let .inbound(.extensionUIRequest(request)):
            let key = PendingExtensionDialog.Key(generation: generation, requestId: request.id)
            guard !closing, !answeredDialogs.contains(key), !live.blockingDialogs.contains(where: { $0.id == key }) else { return }
            apply(.extensionUIRequest(generation: generation, request: request))
        case .framingError(.recordTooLarge) where live.pendingReconciliationCommandId != nil:
            oversizeCommandID = live.pendingReconciliationCommandId
            apply(.entriesOversize(generation: generation))
        case .framingError, .decodeError:
            live.lastError = "Pi sent an incompatible RPC record. Disconnect Pi before resuming."
            publish()
        case let .terminated(exitCode, unexpected):
            finishWorker(unexpected: unexpected, reason: "Pi exited (status \(exitCode)). Resume to inspect saved history.")
        case .inbound(.response), .inbound(.unknownInformational), .stderrLine:
            break
        }
    }

    private func finishWorker(unexpected: Bool, reason: String) {
        worker = nil
        if launch == nil { Self.running[live.handle] = nil }
        refreshID = nil
        refreshAgain = false
        oversizeCommandID = nil
        shellStopPending = false
        cancelDialogTimers()
        answeredDialogs.removeAll()
        let generation = live.generation
        if unexpected && !closing {
            apply(.workerUnexpectedExit(generation: generation, reason: reason))
        } else {
            apply(.workerClosed(generation: generation))
        }
    }

    private func apply(_ action: SessionAction, deferredPaint: Bool = false) {
        let stop = live.stopRunState
        let shellID = live.directShellCommandId
        let draft = live.draftText
        let effects = SessionReducer.reduce(state: &live, action: action)
        if draft != live.draftText { draftRevision &+= 1 }
        if case .rpcEvent(_, .agentSettled) = action, stop != .idle {
            live.stopRunState = stop
            live.runPhase = .stopping
        }
        if case let .commandResponse(_, command, _, response) = action {
            switch command {
            case .abortBash:
                live.directShellCommandId = shellID
            case .abort where response.success:
                live.runPhase = .idle
            case .clearQueue where response.success && (try? response.decodeClearQueue()) == nil:
                live.lastError = "Pi could not confirm the queue was cleared. Only the current run will be aborted."
            default:
                break
            }
        }
        if live.directShellOutput.utf8.count > 131_072 {
            live.directShellOutput = String(live.directShellOutput.suffix(32_768))
        }
        execute(effects)
        if deferredPaint {
            schedulePaint()
        } else {
            publish()
        }
    }

    private func execute(_ effects: [SessionEffect]) {
        guard !closing else { return }
        let refreshFirst = effects.contains(.refreshSessionState(generation: live.generation))
        if refreshFirst { refresh() }
        for effect in effects {
            switch effect {
            case let .sendCommand(generation, id, command):
                send(command, id: id, generation: generation)
            case let .sendExtensionUIResponse(generation, response):
                sendDialog(response, generation: generation)
            case let .scheduleDialogTimeout(generation, requestId, timeout):
                scheduleDialog(generation: generation, requestId: requestId, milliseconds: timeout)
            case let .cancelDialogTimeout(generation, requestId):
                timeouts.removeValue(forKey: .init(generation: generation, requestId: requestId))?.cancel()
            case let .reconcileEntries(_, since):
                if !refreshFirst { reconcile(since: since) }
            case .refreshSessionState:
                break
            case .invalidateAndRehydrate:
                cancelDialogTimers()
                answeredDialogs.removeAll()
                let generation = live.generation
                let reason = "Pi changed the active session before acknowledging the command."
                for id in live.pendingSubmissionCommandIds {
                    _ = SessionReducer.reduce(state: &live, action: .commandLost(generation: generation, commandId: id, reason: reason))
                }
                live.directShellCommandId = nil
                live.directShellOutput = ""
                live.stopRunState = .idle
                live.generation = generation.next()
            }
        }
    }

    private func refresh() {
        if refreshID != nil {
            refreshAgain = true
            return
        }
        let id = Self.commandID()
        refreshID = id
        send(.getState, id: id, generation: live.generation)
    }

    private func reconcile(since: String?) {
        guard !live.historyOversizeBlocked, live.pendingReconciliationCommandId == nil else { return }
        live.isReconcilingHistory = true
        live.reconciliationStartedRevision = live.activityRevision
        let id = Self.commandID()
        _ = SessionReducer.reduce(state: &live, action: .reconciliationCommandSent(generation: live.generation, commandId: id))
        send(.getEntries(since: since), id: id, generation: live.generation)
        publish()
    }

    private func send(_ command: PiRPCCommand, id: String, generation: WorkerGeneration) {
        guard let worker, !closing else { return }
        let revision = draftRevision
        let shellDraft = live.draftText.hasPrefix("!")
        let timeout: Duration?
        switch command {
        case .getEntries: timeout = .seconds(10)
        case .getState: timeout = .seconds(8)
        case .clearQueue, .abort, .abortBash: timeout = .seconds(5)
        default: timeout = nil
        }
        requests[id] = Task { [weak self] in
            let result: Result<PiRPCResponse, Error>
            do {
                result = .success(try await worker.send(command, timeout: timeout))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            requests[id] = nil
            guard live.generation == generation, !closing, self.worker?.generation == worker.generation else { return }
            receiveReceipt(result, command: command, id: id, draftRevision: revision, shellDraft: shellDraft)
        }
    }

    private func receiveReceipt(
        _ result: Result<PiRPCResponse, Error>, command: PiRPCCommand, id: String, draftRevision: UInt64, shellDraft: Bool
    ) {
        let generation = live.generation
        if id == oversizeCommandID {
            oversizeCommandID = nil
            return
        }
        if command == .abortBash { shellStopPending = false }
        switch result {
        case let .success(response):
            if case .bash = command, response.success { live.activityRevision &+= 1 }
            apply(.commandResponse(generation: generation, command: command, commandId: id, response: response))
            switch command {
            case .prompt, .steer, .followUp:
                if case .accepted = live.submission, self.draftRevision == draftRevision { live.draftText = "" }
            case .bash where response.success:
                if self.draftRevision == draftRevision, shellDraft { live.draftText = "" }
                if !Self.isActive(live.runPhase) {
                    live.isReconcilingHistory = !live.historyOversizeBlocked
                    refresh()
                }
            default:
                break
            }
        case let .failure(error):
            let reason = "Pi did not acknowledge \(command.wireType). Check the conversation before trying again."
            let shellWasPending = live.directShellCommandId == id
            apply(.commandLost(generation: generation, commandId: id, reason: reason))
            if shellWasPending { live.submission = .unknownOutcome(reason) }
            if let workerError = error as? PiRPCWorkerError {
                switch workerError {
                case .outboundQueueFull, .outboundRecordTooLarge:
                    if case .unknownOutcome = live.submission { live.submission = .rejected("Pi could not accept the command.") }
                default: break
                }
            }
            live.lastError = reason
        }
        if id == refreshID {
            refreshID = nil
            if refreshAgain {
                refreshAgain = false
                refresh()
            } else if live.isReconcilingHistory && live.pendingReconciliationCommandId == nil {
                reconcile(since: live.lastAppendedEntryId)
            }
        }
        if case .getEntries = command, case .success = result, live.needsDeferredReconciliation, live.runPhase == .idle {
            reconcile(since: live.lastAppendedEntryId)
        }
        publish()
    }

    private func sendDialog(_ response: ExtensionUIResponse, generation: WorkerGeneration) {
        guard let worker else { return }
        let id = Self.commandID()
        requests[id] = Task { [weak self] in
            defer { self?.requests[id] = nil }
            do {
                try await worker.sendExtensionUIResponse(response)
            } catch {
                guard let self, !closing, live.generation == generation else { return }
                live.lastError = "Pi did not receive the dialog answer. Disconnect Pi if it is still waiting."
                publish()
            }
        }
    }

    private func scheduleDialog(generation: WorkerGeneration, requestId: String, milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds > 0 else { return }
        let key = PendingExtensionDialog.Key(generation: generation, requestId: requestId)
        timeouts[key] = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(milliseconds / 1_000))
            } catch { return }
            self?.cancelDialog(key)
        }
    }

    private func cancelDialogTimers() {
        for task in timeouts.values { task.cancel() }
        timeouts.removeAll()
    }

    private func schedulePaint() {
        guard paint == nil else { return }
        paint = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(16))
            } catch { return }
            self?.publish()
        }
    }

    private func publish() {
        paint?.cancel()
        paint = nil
        state = live
        let updated = SessionControls(live)
        if controls != updated { controls = updated }
        let updatedTranscript = SessionTranscript(live)
        if transcript != updatedTranscript { transcript = updatedTranscript }
    }

    private static func commandID() -> String { UUID().uuidString }

    private static func setupMessage(_ error: Error) -> String {
        switch error {
        case PiExecutableResolverError.missingExecutable, PiExecutableResolverError.notExecutable:
            return "Install Pi 1.7.0 or newer, or choose its executable in setup. Then try again."
        case PiExecutableResolverError.unsupportedVersion:
            return "Update Pi to 1.7.0 or newer, then try again."
        case PiExecutableResolverError.probeFailed:
            return "Check that Pi and Node work in Terminal with pi --version, then try again."
        case PiWorkerLaunchError.missingSessionFile:
            return "The saved Pi session file could not be found. Locate it before resuming."
        case let BindingError.invalidState(message):
            return message ?? "Pi did not return a compatible session state. Check Pi and its extensions in Terminal."
        case BindingError.unexpectedSession:
            return "Pi did not open the requested session file. Check it in Terminal before trying again."
        default:
            return "Could not start Pi. Check the workspace and try pi --version in Terminal."
        }
    }

    private enum BindingError: Error {
        case invalidState(String?)
        case unexpectedSession
    }
}

struct SessionTranscript: Equatable {
    let authoritativeRows: [TimelineRow]
    let overlay: StreamingOverlay
    let tools: [String: ToolCallItem]
    let historyTruncated: Bool
    let directShellCommandId: String?
    let directShellOutput: String

    var rows: [TimelineRow] { authoritativeRows + overlay.rows }

    init(_ state: SessionState) {
        authoritativeRows = state.authoritativeRows
        overlay = state.streamingOverlay
        tools = state.tools
        historyTruncated = state.historyTruncated
        directShellCommandId = state.directShellCommandId
        directShellOutput = state.directShellOutput
    }
}

struct SessionControls: Equatable {
    let workerPhase: WorkerPhase
    let runPhase: RunPhase
    let submission: SubmissionState
    let queue: QueueState
    let sessionFile: URL?
    let workingDirectory: URL?
    let sessionName: String?
    let temporaryTitle: String?
    let blockingDialogs: [PendingExtensionDialog]
    let notices: [ExtensionNotice]
    let statuses: [String: String]
    let widgetsAbove: [String: [String]]
    let widgetsBelow: [String: [String]]
    let pendingPrefill: String?
    let draftText: String
    let thinkingLevel: ThinkingLevel?
    let isReconcilingHistory: Bool
    let lastError: String?
    let directShellCommandId: String?
    let stopRunState: StopRunState
    let canSubmit: Bool

    @MainActor init(_ state: SessionState) {
        workerPhase = state.workerPhase
        runPhase = state.runPhase
        submission = state.submission
        queue = state.queue
        sessionFile = state.sessionFile
        workingDirectory = state.workingDirectory
        sessionName = state.sessionName
        temporaryTitle = state.temporaryTitle
        blockingDialogs = state.blockingDialogs
        notices = state.notices
        statuses = state.statuses
        widgetsAbove = state.widgetsAbove
        widgetsBelow = state.widgetsBelow
        pendingPrefill = state.pendingPrefill
        draftText = state.draftText
        thinkingLevel = state.thinkingLevel
        isReconcilingHistory = state.isReconcilingHistory
        lastError = state.lastError
        directShellCommandId = state.directShellCommandId
        stopRunState = state.stopRunState
        canSubmit = SessionCoordinator.canSubmit(state)
    }
}
