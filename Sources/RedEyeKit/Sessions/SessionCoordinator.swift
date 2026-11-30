import Foundation
import Observation

@MainActor
@Observable
public final class SessionCoordinator {
    public typealias WorkerFactory = @MainActor (URL, PiWorkerLaunchOptions.SessionMode) async throws -> any PiRPCWorkerClient

    public private(set) var state: SessionState
    private(set) var controls: SessionControls
    private(set) var transcript: SessionTranscript
    private(set) var librarySummary: LibrarySessionSummary
    var draftPinned = false
    private(set) var attachments: [ComposerAttachment] = []
    private(set) var selectedModel: JSONValue?
    private var offlineCatalog: (workspace: URL?, options: OfflineModelCatalog)?
    private(set) var pendingModelSelection: ModelOption?
    private(set) var pendingThinkingSelection: ThinkingLevel?
    private var configuringLaunch = false
    private(set) var contextUsage = ContextUsageSnapshot.empty
    private(set) var contextRevision = 0
    private(set) var answeringModel: String?
    @ObservationIgnored private var lastLibraryActivity: Date?
    @ObservationIgnored private var launchingToSend = false
    private let createdAt = Date()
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
    @ObservationIgnored weak var registry: SessionRegistry?
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var closingTask: Task<Void, Never>?
    @ObservationIgnored private var parking = false
    @ObservationIgnored private var actionRequests: [String: Task<PiRPCResponse, Error>] = [:]
    private var replacingBinding = false
    @ObservationIgnored private var reportedPendingMessages = 0
    @ObservationIgnored private var runLifecycleRevision: UInt64 = 0
    private var awaitingRunStart = false
    public var keepLive = false {
        didSet { parkingStateChanged() }
    }
    @ObservationIgnored private var draftRevision: UInt64 = 0
    @ObservationIgnored private var shellStopPending = false
    @ObservationIgnored private var refreshID: String?
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var oversizeCommandID: String?
    @ObservationIgnored private var localHistoryTask: Task<Void, Never>?
    @ObservationIgnored private var previewRevision: UInt64 = 0
    @ObservationIgnored private var previewedSessionFile: URL?
    @ObservationIgnored private var previewFileStamp: PreviewFileStamp?
    @ObservationIgnored private var inFlightPreviewStamp: PreviewFileStamp?
    @ObservationIgnored private var reconciliationWaiters: [UUID: (generation: WorkerGeneration, continuation: CheckedContinuation<Void, Never>)] = [:]
    @ObservationIgnored var localHistoryReader: @Sendable (URL) async throws -> LocalSessionHistoryResult = {
        try await LocalSessionHistoryReader.read(from: $0)
    }

    private struct PreviewFileStamp: Equatable {
        let canonicalPath: String
        let modificationDate: Date
        let fileSize: Int

        static func current(for canonicalFile: URL) -> PreviewFileStamp? {
            let freshURL = URL(fileURLWithPath: canonicalFile.path)
            guard let values = try? freshURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modificationDate = values.contentModificationDate,
                  let fileSize = values.fileSize else {
                return nil
            }
            return PreviewFileStamp(
                canonicalPath: canonicalFile.path,
                modificationDate: modificationDate,
                fileSize: fileSize
            )
        }
    }

    public init(state: SessionState = SessionState(), executableURL: URL? = nil, workerFactory: WorkerFactory? = nil) {
        self.state = state
        controls = SessionControls(state)
        transcript = SessionTranscript(state)
        librarySummary = LibrarySessionSummary(state, createdAt: createdAt, lastActivity: nil, hasWorker: false)
        live = state
        makeWorker = workerFactory
        self.executableURL = executableURL
    }

    private static let resolver = PiExecutableResolver()
    private static var running: [ObjectIdentifier: SessionCoordinator] = [:]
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

    public var isRunActive: Bool { Self.isActive(controls.runPhase) || controls.stopRunState != .idle || awaitingRunStart }
    public var canSubmit: Bool {
        controls.canSubmit && !configuringLaunch && !awaitingRunStart && !replacingBinding && !closing && acceptsWork
    }
    public var needsExplicitResume: Bool { controls.needsExplicitResume }

    var ownsWorker: Bool { launch != nil || worker != nil || closingTask != nil }
    var isOpenForSelection: Bool { !closing && (launch != nil || worker != nil) }
    var isUntouchedEmptyDraft: Bool {
        live.sessionFile == nil && live.sessionId == nil && !ownsWorker && !draftPinned &&
            live.workingDirectory == nil &&
            live.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            attachments.isEmpty && pendingModelSelection == nil && pendingThinkingSelection == nil &&
            live.authoritativeRows.isEmpty &&
            live.streamingOverlay.rows.isEmpty && live.lastError == nil
    }

    var canRefreshContext: Bool {
        guard controls.workerPhase == .ready, !configuringLaunch else { return false }
        if case .compacting = controls.runPhase { return false }
        return true
    }

    func waitForParking() async {
        if parking { await closingTask?.value }
    }

    var hasActiveWork: Bool {
        launchingToSend || !live.pendingSubmissionCommandIds.isEmpty || Self.isActive(live.runPhase) ||
            live.stopRunState != .idle || awaitingRunStart || live.directShellCommandId != nil ||
            live.tools.values.contains(where: \.isActive)
    }

    private var acceptsWork: Bool { !Self.isQuitting && registry?.permitsLaunch != false }

    func isEligibleToPark(using policy: WorkerParkingPolicy, isDisplayed: Bool) -> Bool {
        guard worker != nil, !closing, acceptsWork else { return false }
        let pending = launch != nil || !requests.isEmpty || !actionRequests.isEmpty || replacingBinding ||
            awaitingRunStart || reportedPendingMessages > 0 || localHistoryTask != nil
        return policy.isEligible(live, isDisplayed: isDisplayed, keepLive: keepLive, hasPendingRequests: pending)
    }
    public var canStopRun: Bool { isRunActive && controls.workerPhase == .ready && controls.stopRunState == .idle }

    private static func isActive(_ phase: RunPhase) -> Bool {
        switch phase {
        case .working, .retrying, .compacting, .stopping: true
        case .idle, .interrupted: false
        }
    }

    fileprivate static func canSubmit(_ state: SessionState) -> Bool {
        let reconcilingLiveWorker = state.isReconcilingHistory && state.workerPhase != .dormant
        return state.workerPhase != .starting && state.workerPhase != .stopping &&
            state.stopRunState == .idle && state.pendingSubmissionCommandIds.isEmpty &&
            !reconcilingLiveWorker && state.directShellCommandId == nil
    }

    func chooseExecutable(_ url: URL) {
        executableURL = url
    }

    public func chooseWorkspace(_ directory: URL?) {
        guard worker == nil, launch == nil, !closing, live.sessionFile == nil else { return }
        live.workingDirectory = directory?.standardizedFileURL.resolvingSymlinksInPath()
        publish()
    }

    public func submitDraft() { submitComposerDraft(steering: false) }

    public func queueFollowUp() {
        if isRunActive { submitComposerDraft(steering: false) }
    }

    public func steerNextTurn() {
        if isRunActive { submitComposerDraft(steering: true) }
    }

    func submitComposerDraft(steering: Bool, text: String? = nil) {
        guard canSubmit, Self.canSubmit(live), launch == nil else { return }
        let draft = text ?? live.draftText
        let id = Self.commandID()
        do {
            if draft.hasPrefix("!") {
                guard !steering else { return }
                guard attachments.isEmpty else {
                    live.lastError = "Remove attachments before running a shell command."
                    publish()
                    return
                }
                let excluded = draft.hasPrefix("!!")
                let command = String(draft.dropFirst(excluded ? 2 : 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !command.isEmpty else { return }
                submit(.runDirectShell(command: command, excludeFromContext: excluded, commandId: id))
                return
            }
            let policy = attachments.contains(where: \.isImage) ? imagePolicy : .default
            let payload = try ComposerAttachmentValidator.composePrompt(text: draft, attachments: attachments, policy: policy)
            guard !payload.message.isEmpty || !payload.images.isEmpty else { return }
            var behavior: StreamingBehavior?
            if Self.isActive(live.runPhase) { behavior = steering ? .steer : .followUp }
            else if steering { return }
            submit(.submit(message: payload.message, images: payload.images, streamingBehavior: behavior, commandId: id))
        } catch {
            live.lastError = error.localizedDescription
            publish()
        }
    }

    var imagePolicy: ComposerImagePolicy {
        let supportsImages = selectedModel?["input"]?.arrayValue?.contains(.string("image")) ?? true
        return ComposerImagePolicy(blockImages: PiSettingsStore.blocksImages(in: live.workingDirectory),
                                   modelSupportsImages: supportsImages)
    }

    func attachImage(_ data: Data, filename: String, mimeType: String, policy: ComposerImagePolicy) throws {
        try addAttachment(ComposerAttachmentValidator.makeImage(filename: filename, mimeType: mimeType, data: data, policy: policy))
    }

    func addAttachment(_ attachment: ComposerAttachment) throws {
        var updated = attachments.filter { $0.id != attachment.id }
        updated.append(attachment)
        try ComposerAttachmentValidator.validateTotalSize(updated)
        attachments = updated
        draftRevision &+= 1
    }

    func removeAttachment(_ id: String) {
        attachments.removeAll { $0.id == id }
        draftRevision &+= 1
    }

    public func stopRun() {
        guard worker != nil, !closing, live.stopRunState == .idle, isRunActive else { return }
        apply(.stopRun(clearQueueCommandId: Self.commandID(), abortCommandId: Self.commandID()))
    }

    public func runDirectShell(_ command: String, excludeFromContext: Bool) {
        guard worker != nil, canSubmit, Self.canSubmit(live), !command.isEmpty else { return }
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
    func replaceWithPrefill() { apply(.dismissPrefill(accept: true)) }

    func resolveRecoveredQueue(restore: Bool) { apply(.resolveRecoveredQueue(restore: restore)) }

    public func dismissError() { apply(.dismissError) }

    func waitForLaunch() async { await launch?.value }

    func forgetTrashedFile() {
        guard !ownsWorker else { return }
        live.sessionFile = nil
        live.sessionId = nil
        live.sessionName = nil
        lastLibraryActivity = nil
        resetHistory()
        resetContext()
        publish()
    }

    public func invalidatePreviewCache() {
        previewedSessionFile = nil
        previewFileStamp = nil
        inFlightPreviewStamp = nil
        guard !ownsWorker else { return }
        if localHistoryTask != nil {
            previewRevision &+= 1
            localHistoryTask?.cancel()
            localHistoryTask = nil
            if live.isReconcilingHistory {
                live.isReconcilingHistory = false
                publish()
            }
        }
    }

    public func previewSavedSession(sessionFile: URL, workingDirectory: URL? = nil) {
        guard !ownsWorker, !closing else { return }
        let canonicalSessionFile = SessionRegistry.canonicalSessionFileURL(sessionFile)
        let canonicalWorkspace = workingDirectory?.standardizedFileURL.resolvingSymlinksInPath()
        let currentStamp = PreviewFileStamp.current(for: canonicalSessionFile)
        if localHistoryTask != nil,
           live.sessionFile == canonicalSessionFile,
           let currentStamp,
           inFlightPreviewStamp == currentStamp {
            if let canonicalWorkspace, live.workingDirectory == nil {
                live.workingDirectory = canonicalWorkspace
                publish()
            }
            return
        }
        if let currentStamp,
           previewedSessionFile == canonicalSessionFile,
           previewFileStamp == currentStamp,
           live.sessionFile == canonicalSessionFile,
           !live.isReconcilingHistory {
            if let canonicalWorkspace, live.workingDirectory == nil {
                live.workingDirectory = canonicalWorkspace
                publish()
            }
            return
        }
        if live.sessionFile != canonicalSessionFile {
            resetHistory()
            resetContext()
            live.sessionId = nil
            live.sessionName = nil
            lastLibraryActivity = nil
        } else {
            localHistoryTask?.cancel()
            localHistoryTask = nil
        }
        previewedSessionFile = nil
        previewFileStamp = nil
        inFlightPreviewStamp = currentStamp
        live.sessionFile = canonicalSessionFile
        if let canonicalWorkspace {
            live.workingDirectory = canonicalWorkspace
        }
        live.isEphemeral = false
        live.lastError = nil
        previewRevision &+= 1
        let expectedRevision = previewRevision
        let generation = live.generation
        let reader = localHistoryReader
        live.isReconcilingHistory = true
        publish()

        localHistoryTask = Task { [weak self] in
            do {
                let loadStamp = PreviewFileStamp.current(for: canonicalSessionFile)
                let result = try await reader(canonicalSessionFile)
                guard let self else { return }
                guard !Task.isCancelled,
                      !closing,
                      !ownsWorker,
                      previewRevision == expectedRevision,
                      live.generation == generation,
                      live.sessionFile == canonicalSessionFile else {
                    return
                }
                localHistoryTask = nil
                inFlightPreviewStamp = nil
                if live.workingDirectory == nil, let cwd = result.workingDirectory {
                    live.workingDirectory = cwd
                }
                if let sessionId = result.sessionId {
                    live.sessionId = sessionId
                }
                live.sessionName = result.sessionName
                live.entriesById = result.entriesById
                live.activeLeafId = result.leafId
                live.lastAppendedEntryId = result.lastEntryId
                live.authoritativeRows = SessionReconciler.projectActiveBranch(
                    entriesById: result.entriesById,
                    leafId: result.leafId
                )
                live.streamingOverlay.clear()
                live.isReconcilingHistory = false
                live.historyTruncated = result.truncated
                previewedSessionFile = canonicalSessionFile
                previewFileStamp = loadStamp
                publish()
            } catch is CancellationError {
                guard let self else { return }
                if previewRevision == expectedRevision, !ownsWorker {
                    localHistoryTask = nil
                    inFlightPreviewStamp = nil
                    if live.isReconcilingHistory {
                        live.isReconcilingHistory = false
                        publish()
                    }
                }
            } catch {
                guard let self else { return }
                guard !Task.isCancelled,
                      !closing,
                      !ownsWorker,
                      previewRevision == expectedRevision,
                      live.generation == generation,
                      live.sessionFile == canonicalSessionFile else {
                    return
                }
                localHistoryTask = nil
                inFlightPreviewStamp = nil
                live.isReconcilingHistory = false
                live.lastError = "Could not read local conversation history."
                publish()
            }
        }
    }

    public func waitForPreviewLoad() async {
        if !ownsWorker {
            await localHistoryTask?.value
        }
    }

    func cancelPreviewLoad() {
        guard !ownsWorker else { return }
        previewRevision &+= 1
        localHistoryTask?.cancel()
        localHistoryTask = nil
        inFlightPreviewStamp = nil
        if live.isReconcilingHistory {
            live.isReconcilingHistory = false
            publish()
        }
    }

    func ensureResumedForLiveAction(waitForReconciliation shouldWaitForReconciliation: Bool = false) async {
        if worker == nil, launch == nil, !closing, acceptsWork,
           live.workerPhase == .dormant, !hasUnresolvedOutcome,
           let file = live.sessionFile, let directory = live.workingDirectory {
            resumeSavedSession(sessionFile: file, workingDirectory: directory)
        }
        await waitForLaunch()
        if shouldWaitForReconciliation {
            await waitForReconciliation()
        }
    }

    func waitForReconciliation() async {
        guard live.workerPhase == .ready, !closing, !Task.isCancelled else { return }
        let startGeneration = live.generation
        while isReconciliationInFlight(generation: startGeneration) {
            let waiterID = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled || !isReconciliationInFlight(generation: startGeneration) {
                        continuation.resume()
                    } else {
                        reconciliationWaiters[waiterID] = (generation: startGeneration, continuation: continuation)
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.resumeReconciliationWaiter(waiterID)
                }
            }
            if Task.isCancelled { break }
        }
    }

    private func isReconciliationInFlight(generation: WorkerGeneration) -> Bool {
        guard live.workerPhase == .ready, !closing, live.generation == generation else {
            return false
        }
        if live.isReconcilingHistory || live.pendingReconciliationCommandId != nil || localHistoryTask != nil {
            return true
        }
        if let oversizeCommandID, requests[oversizeCommandID] != nil {
            return true
        }
        return false
    }

    private func resumeReconciliationWaiter(_ waiterID: UUID) {
        reconciliationWaiters.removeValue(forKey: waiterID)?.continuation.resume()
    }

    private func notifyReconciliationWaiters() {
        guard !reconciliationWaiters.isEmpty else { return }
        let keys = Array(reconciliationWaiters.keys)
        for key in keys {
            guard let waiter = reconciliationWaiters[key],
                  !isReconciliationInFlight(generation: waiter.generation) else {
                continue
            }
            reconciliationWaiters.removeValue(forKey: key)
            waiter.continuation.resume()
        }
    }

    public func resumeSavedSession(sessionFile: URL, workingDirectory: URL) {
        guard worker == nil, launch == nil, !closing, acceptsWork else { return }
        let canonicalSessionFile = SessionRegistry.canonicalSessionFileURL(sessionFile)
        let canonicalWorkspace = workingDirectory.standardizedFileURL.resolvingSymlinksInPath()
        live.sessionFile = canonicalSessionFile
        live.workingDirectory = canonicalWorkspace
        publish()
        start(in: canonicalWorkspace, mode: .resume(sessionFile: canonicalSessionFile))
    }

    public func copyLastReply() async -> String? {
        guard !closing, !replacingBinding, acceptsWork else { return nil }
        if let worker {
            guard let response = try? await perform(.getLastAssistantText, on: worker, timeout: .seconds(5)) else { return nil }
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
        await closeWorker(parking: false)
    }

    public func parkWorker() async {
        guard isEligibleToPark(using: WorkerParkingPolicy(), isDisplayed: false) else { return }
        await closeWorker(parking: true)
    }

    private func closeWorker(parking: Bool) async {
        if let closingTask {
            await closingTask.value
            return
        }
        closing = true
        self.parking = parking
        launch?.cancel()
        localHistoryTask?.cancel()
        localHistoryTask = nil
        cancelDialogTimers()
        let hasRun = isRunActive || live.tools.values.contains(where: \.isActive)
        let hasQueue = !live.queue.steering.isEmpty || !live.queue.followUp.isEmpty || reportedPendingMessages > 0
        let hasShell = live.directShellCommandId != nil
        let dialogs = live.blockingDialogs
        apply(.workerStopping(generation: live.generation))
        let task = Task {
            await launch?.value
            if let worker {
                for dialog in dialogs where !answeredDialogs.contains(dialog.id) {
                    sendDialog(.cancelled(id: dialog.requestId), generation: dialog.generation)
                }
                if hasShell { _ = try? await worker.send(.abortBash, timeout: .seconds(1)) }
                if hasQueue { _ = try? await worker.send(.clearQueue, timeout: .seconds(1)) }
                if hasRun || !dialogs.isEmpty { _ = try? await worker.send(.abort, timeout: .seconds(1)) }
                await worker.shutdown()
            }
            await reader?.value
            reader = nil
            for task in Array(requests.values) { await task.value }
            for task in Array(actionRequests.values) { _ = await task.result }
            apply(.workerClosed(generation: live.generation))
            if parking {
                resetHistory()
                live.workerPhase = .dormant
            }
            Self.running[ObjectIdentifier(self)] = nil
            closingTask = nil
            self.parking = false
            closing = false
            publish()
        }
        closingTask = task
        await task.value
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
        if let sessionFile = live.sessionFile {
            if live.workerPhase == .dormant, !hasUnresolvedOutcome {
                start(in: workspace, mode: .resume(sessionFile: sessionFile), initialAction: action)
            } else {
                live.lastError = "Resume the saved conversation before sending. Your draft has not been sent."
                publish()
            }
            return
        }
        start(in: workspace, mode: .newPersistent, initialAction: action)
    }

    private var hasUnresolvedOutcome: Bool {
        if case .unknownOutcome = live.submission { return true }
        if case .interrupted = live.runPhase { return true }
        return false
    }

    private func start(in directory: URL, mode: PiWorkerLaunchOptions.SessionMode, initialAction: SessionAction? = nil) {
        guard acceptsWork else { return }
        let workspace = directory.standardizedFileURL.resolvingSymlinksInPath()
        let draftAtLaunch = draftRevision
        let pendingGeneration = live.generation.next()
        launchingToSend = initialAction != nil
        previewRevision &+= 1
        localHistoryTask?.cancel()
        localHistoryTask = nil
        previewedSessionFile = nil
        previewFileStamp = nil
        inFlightPreviewStamp = nil
        live.isReconcilingHistory = false
        resetContext()
        live.lastError = nil
        apply(.workerStarting(generation: pendingGeneration))
        let factory = makeWorker ?? Self.defaultFactory(executableURL: executableURL)
        Self.running[ObjectIdentifier(self)] = self
        launch = Task { [weak self] in
            guard let self else { return }
            defer {
                launch = nil
                launchingToSend = false
                publishLibrarySummary()
                if worker == nil && !closing { Self.running[ObjectIdentifier(self)] = nil }
                parkingStateChanged()
            }
            do {
                await registry?.prepareToLaunch(live.handle)
                try Task.checkCancellation()
                guard acceptsWork else { return }
                let worker = try await factory(workspace, mode)
                guard !Task.isCancelled, acceptsWork else {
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
                configuringLaunch = pendingModelSelection != nil || pendingThinkingSelection != nil
                receiveHandshake(response, mode: mode, rpcState: rpcState, deferInitialReconciliation: initialAction != nil)
                let choicesApplied = await applyLaunchSelections(sending: initialAction != nil)
                guard !closing, !Task.isCancelled, self.worker?.generation == worker.generation else { return }
                var dispatchedInitialAction = false
                if choicesApplied, let initialAction, draftAtLaunch == draftRevision, Self.canSubmit(live) {
                    let policy = attachments.contains(where: \.isImage) ? imagePolicy : .default
                    do {
                        try ComposerAttachmentValidator.validateForSubmission(attachments: attachments, policy: policy)
                        apply(initialAction)
                        dispatchedInitialAction = true
                    } catch {
                        live.lastError = error.localizedDescription
                        publish()
                    }
                }
                if case .resume = mode, initialAction != nil, !dispatchedInitialAction, !live.isReconcilingHistory {
                    reconcile(since: nil)
                }
            } catch {
                guard !closing, !Task.isCancelled else { return }
                let failedGeneration = live.generation
                if let worker { await worker.shutdown() }
                await reader?.value
                guard live.generation == failedGeneration, !closing else { return }
                apply(.workerFailed(generation: failedGeneration, error: Self.setupMessage(error)))
            }
        }
    }

    private func applyLaunchSelections(sending: Bool) async -> Bool {
        guard configuringLaunch else { return true }
        defer {
            pendingModelSelection = nil
            pendingThinkingSelection = nil
            configuringLaunch = false
        }
        let generation = live.generation
        do {
            var changedModel = false
            if let model = pendingModelSelection, model.id != selectedModelLabel {
                let command = PiRPCCommand.setModel(provider: model.provider, modelId: model.modelID)
                let reply = try await request(command, timeout: nil, duringLaunch: true)
                guard reply.data.flatMap({ ModelOption($0) })?.id == model.id else {
                    throw PiRPCDecodeError.missingField("model")
                }
                changedModel = true
            }
            if let level = pendingThinkingSelection, changedModel || level != live.thinkingLevel {
                let reply = try await request(.getAvailableThinkingLevels, duringLaunch: true)
                guard try reply.decodeAvailableThinkingLevels().contains(level) else {
                    throw SessionRPCActionError.rejected("This model doesn’t support the selected thinking level.")
                }
                _ = try await request(.setThinkingLevel(level), duringLaunch: true)
            }
            return true
        } catch {
            guard !closing, !Task.isCancelled, live.generation == generation, worker != nil else { return false }
            let message = "The selected model or thinking level couldn’t be applied. Review your choices and try again."
            live.lastError = sending ? "Your message wasn’t sent. \(message)" : message
            publish()
            return false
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

    private func receiveHandshake(
        _ response: PiRPCResponse,
        mode: PiWorkerLaunchOptions.SessionMode,
        rpcState: RPCSessionState,
        deferInitialReconciliation: Bool = false
    ) {
        if case .resume = mode {
            if deferInitialReconciliation {
                live.streamingOverlay.clear()
                live.tools.removeAll()
                live.historyOversizeBlocked = false
            } else {
                resetHistory()
            }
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
        if case .resume = mode {
            if deferInitialReconciliation {
                if live.entriesById.isEmpty {
                    live.needsDeferredReconciliation = true
                }
            } else {
                reconcile(since: nil)
            }
        }
    }

    private func resetHistory() {
        previewRevision &+= 1
        localHistoryTask?.cancel()
        localHistoryTask = nil
        previewedSessionFile = nil
        previewFileStamp = nil
        inFlightPreviewStamp = nil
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
            switch event {
            case let .messageStart(message):
                updateAnsweringModel(from: message)
            case let .messageEnd(message):
                let role = message["role"]?.stringValue
                if role == "assistant" || role == "user" { lastLibraryActivity = Date() }
                updateAnsweringModel(from: message)
            case .compactionStart:
                contextUsage = contextUsage.invalidated(reason: .compacted)
                contextRevision += 1
            case .compactionEnd:
                contextRevision += 1
            case .agentStart, .agentSettled:
                runLifecycleRevision &+= 1
                awaitingRunStart = false
                if case .agentSettled = event {
                    lastLibraryActivity = Date()
                    contextRevision += 1
                }
            case .queueUpdate:
                reportedPendingMessages = 0
            default:
                break
            }
            if case let .bashExecutionUpdate(_, delta) = event {
                guard let id = live.directShellCommandId else { return }
                apply(.rpcEvent(generation: generation, event: .bashExecutionUpdate(id: id, delta: String(delta.suffix(65_536)))), deferredPaint: true)
            } else {
                apply(.rpcEvent(generation: generation, event: event), deferredPaint: event.isDroppable)
            }
        case let .inbound(.extensionUIRequest(request)):
            let key = PendingExtensionDialog.Key(generation: generation, requestId: request.id)
            guard !closing, !answeredDialogs.contains(key), !live.blockingDialogs.contains(where: { $0.id == key }) else { return }
            if case let .setEditorText(_, text) = request, live.draftText.isEmpty, !attachments.isEmpty {
                live.pendingPrefill = text
                publish()
            } else {
                apply(.extensionUIRequest(generation: generation, request: request))
            }
        case .framingError(.recordTooLarge) where live.pendingReconciliationCommandId != nil:
            oversizeCommandID = live.pendingReconciliationCommandId
            if let sessionFile = live.sessionFile,
               FileManager.default.isReadableFile(atPath: sessionFile.path) {
                live.pendingReconciliationCommandId = nil
                live.reconciliationStartedRevision = nil
                live.historyOversizeBlocked = true
                startLocalHistoryFallback(
                    sessionFile: sessionFile,
                    generation: generation,
                    workerGeneration: workerGeneration
                )
            } else {
                apply(.entriesOversize(generation: generation))
            }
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
        localHistoryTask?.cancel()
        localHistoryTask = nil
        if launch == nil && !closing { Self.running[ObjectIdentifier(self)] = nil }
        if awaitingRunStart { live.runPhase = .working }
        awaitingRunStart = false
        reportedPendingMessages = 0
        refreshID = nil
        refreshAgain = false
        oversizeCommandID = nil
        shellStopPending = false
        resetContext()
        live.notices.removeAll()
        live.statuses.removeAll()
        live.widgetsAbove.removeAll()
        live.widgetsBelow.removeAll()
        live.temporaryTitle = nil
        live.pendingPrefill = nil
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
        let oldName = live.sessionName
        let oldSessionID = live.sessionId
        let oldFile = live.sessionFile
        let effects = SessionReducer.reduce(state: &live, action: action)
        if draft != live.draftText { draftRevision &+= 1 }
        if case .rpcEvent(_, .agentSettled) = action, stop != .idle {
            live.stopRunState = stop
            live.runPhase = .stopping
        }
        if case let .commandResponse(_, command, _, response) = action {
            switch command {
            case .getState:
                if let rpcState = try? response.decodeSessionState(), response.success {
                    reportedPendingMessages = rpcState.pendingMessageCount
                    if oldSessionID != live.sessionId || oldFile != live.sessionFile {
                        lastLibraryActivity = nil
                        resetContext()
                    }
                    updateSelectedModel(rpcState.model)
                }
            case .setModel where response.success:
                updateSelectedModel(response.data)
            case .cycleModel where response.success:
                if let model = response.data?["model"] { updateSelectedModel(model) }
            case .compact where response.success:
                contextRevision += 1
            case .clearQueue where response.success && (try? response.decodeClearQueue()) != nil:
                reportedPendingMessages = 0
            case .abortBash:
                live.directShellCommandId = shellID
            case .abort where response.success:
                awaitingRunStart = false
                live.runPhase = .idle
            case .clearQueue where response.success && (try? response.decodeClearQueue()) == nil:
                live.lastError = "Pi could not confirm the queue was cleared. Only the current run will be aborted."
            default:
                break
            }
        }
        switch action {
        case .rpcEvent(_, .sessionInfoChanged), .commandResponse(_, .setSessionName, _, _):
            if oldName != live.sessionName { lastLibraryActivity = Date() }
        default: break
        }
        if live.directShellOutput.utf8.count > 131_072 {
            live.directShellOutput = String(live.directShellOutput.suffix(32_768))
        }
        execute(effects)
        if live.historyOversizeBlocked,
           live.needsDeferredReconciliation,
           !(live.historyTruncated && !live.authoritativeRows.isEmpty),
           live.workerPhase == .ready,
           live.runPhase == .idle,
           !live.isReconcilingHistory,
           localHistoryTask == nil,
           let sessionFile = live.sessionFile,
           let workerGeneration = worker?.generation {
            live.needsDeferredReconciliation = false
            startLocalHistoryFallback(
                sessionFile: sessionFile,
                generation: live.generation,
                workerGeneration: workerGeneration
            )
        }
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
                localHistoryTask?.cancel()
                localHistoryTask = nil
                cancelDialogTimers()
                answeredDialogs.removeAll()
                let generation = live.generation
                let reason = "Pi changed the active session before acknowledging the command."
                for id in live.pendingSubmissionCommandIds {
                    _ = SessionReducer.reduce(state: &live, action: .commandLost(generation: generation, commandId: id, reason: reason))
                }
                awaitingRunStart = false
                live.directShellCommandId = nil
                live.directShellOutput = ""
                live.stopRunState = .idle
                live.generation = generation.next()
            }
        }
    }

    private func refresh() {
        guard !replacingBinding else { return }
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

    private func startLocalHistoryFallback(
        sessionFile: URL,
        generation: WorkerGeneration,
        workerGeneration: WorkerGeneration
    ) {
        localHistoryTask?.cancel()
        let startedRevision = live.activityRevision
        live.isReconcilingHistory = true
        publish()

        let reader = localHistoryReader
        localHistoryTask = Task { [weak self] in
            do {
                let result = try await reader(sessionFile)
                guard let self else { return }
                guard !Task.isCancelled,
                      !closing,
                      live.generation == generation,
                      live.sessionFile == sessionFile,
                      worker?.generation == workerGeneration else {
                    return
                }
                localHistoryTask = nil
                if live.activityRevision != startedRevision {
                    let skipBecauseAlreadyTruncated = result.truncated
                        && live.historyTruncated
                        && !live.authoritativeRows.isEmpty
                    if !skipBecauseAlreadyTruncated {
                        if live.workerPhase == .ready && live.runPhase == .idle {
                            live.needsDeferredReconciliation = false
                            startLocalHistoryFallback(
                                sessionFile: sessionFile,
                                generation: generation,
                                workerGeneration: workerGeneration
                            )
                        } else {
                            live.isReconcilingHistory = false
                            live.needsDeferredReconciliation = true
                            publish()
                        }
                        return
                    }
                }
                let coversActiveLeaf = live.activeLeafId.map { result.entriesById[$0] != nil } ?? false
                let shouldAdoptSnapshot = !result.truncated
                    || live.authoritativeRows.isEmpty
                    || result.entriesById.count > live.entriesById.count
                    || coversActiveLeaf
                if shouldAdoptSnapshot {
                    live.entriesById = result.entriesById
                    live.activeLeafId = result.leafId
                    if let lastEntryId = result.lastEntryId {
                        live.lastAppendedEntryId = lastEntryId
                    }
                    live.authoritativeRows = SessionReconciler.projectActiveBranch(
                        entriesById: result.entriesById,
                        leafId: result.leafId
                    )
                }
                if !result.truncated {
                    live.streamingOverlay.clear()
                    live.tools = live.tools.filter { $0.value.isActive }
                }
                live.isReconcilingHistory = false
                live.needsDeferredReconciliation = false
                live.historyTruncated = result.truncated
                live.historyOversizeBlocked = true
                publish()
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                guard !Task.isCancelled,
                      !closing,
                      live.generation == generation,
                      live.sessionFile == sessionFile,
                      worker?.generation == workerGeneration else {
                    return
                }
                localHistoryTask = nil
                live.isReconcilingHistory = false
                live.historyTruncated = true
                live.historyOversizeBlocked = true
                publish()
            }
        }
    }

    private func send(_ command: PiRPCCommand, id: String, generation: WorkerGeneration) {
        guard let worker, !closing else { return }
        let revision = draftRevision
        let runRevision = runLifecycleRevision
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
            defer {
                parkingStateChanged()
                notifyReconciliationWaiters()
            }
            guard live.generation == generation, !closing, self.worker?.generation == worker.generation else { return }
            receiveReceipt(result, command: command, id: id, draftRevision: revision, runRevision: runRevision, shellDraft: shellDraft)
        }
    }

    private func receiveReceipt(
        _ result: Result<PiRPCResponse, Error>, command: PiRPCCommand, id: String,
        draftRevision: UInt64, runRevision: UInt64, shellDraft: Bool
    ) {
        let generation = live.generation
        if id == oversizeCommandID {
            oversizeCommandID = nil
            return
        }
        if command == .abortBash { shellStopPending = false }
        switch result {
        case let .success(response):
            if case .prompt = command, response.success, (try? response.decodePromptDisposition()) == .started,
               runRevision == runLifecycleRevision, live.runPhase == .idle {
                awaitingRunStart = true
            }
            if case .bash = command, response.success {
                live.activityRevision &+= 1
                lastLibraryActivity = Date()
            }
            apply(.commandResponse(generation: generation, command: command, commandId: id, response: response))
            switch command {
            case .prompt, .steer, .followUp:
                if case .accepted = live.submission, self.draftRevision == draftRevision {
                    live.draftText = ""
                    attachments.removeAll()
                }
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
        } else if refreshID == nil,
                  live.needsDeferredReconciliation,
                  !awaitingRunStart,
                  live.submission != .accepted(.started),
                  live.runPhase == .idle,
                  !live.isReconcilingHistory,
                  live.pendingReconciliationCommandId == nil,
                  !live.historyOversizeBlocked {
            reconcile(since: live.lastAppendedEntryId)
        }
        publish()
    }

    private func sendDialog(_ response: ExtensionUIResponse, generation: WorkerGeneration) {
        guard let worker else { return }
        let id = Self.commandID()
        requests[id] = Task { [weak self] in
            defer {
                self?.requests[id] = nil
                self?.parkingStateChanged()
            }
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
        publishLibrarySummary()
        parkingStateChanged()
        notifyReconciliationWaiters()
    }

    private func publishLibrarySummary() {
        let fileModifiedAt = previewFileStamp?.canonicalPath == live.sessionFile?.path
            ? previewFileStamp?.modificationDate : nil
        let summary = LibrarySessionSummary(live, createdAt: createdAt, lastActivity: lastLibraryActivity,
                                            hasWorker: ownsWorker || live.workerPhase == .starting,
                                            fileModifiedAt: fileModifiedAt)
        if librarySummary != summary { librarySummary = summary }
    }

    private func parkingStateChanged() {
        registry?.updateParking(for: live.handle)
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

extension SessionCoordinator {
    var canChooseModelAndThinking: Bool {
        guard !configuringLaunch, !closing, acceptsWork else { return false }
        return controls.workerPhase == .ready || (!ownsWorker && controls.workerPhase != .starting)
    }

    var offlineOptions: OfflineModelCatalog {
        guard let offlineCatalog, offlineCatalog.workspace == controls.workingDirectory else { return .init() }
        return offlineCatalog.options
    }

    private var presentedModel: ModelOption? {
        pendingModelSelection ?? selectedModel.flatMap { ModelOption($0) } ?? offlineOptions.defaultModel
    }

    var presentedModelID: String? { presentedModel?.id }
    var presentedModelLabel: String { presentedModel?.label ?? selectedModelLabel ?? "Default Model" }

    var presentedThinkingLevel: ThinkingLevel {
        if let pendingThinkingSelection { return pendingThinkingSelection }
        if controls.workerPhase == .ready, let level = controls.thinkingLevel { return level }
        return offlineOptions.thinkingLevel(for: presentedModel)
    }

    func refreshOfflineOptions(environment: [String: String]? = nil) async {
        let workspace = controls.workingDirectory
        let catalog = await Task.detached(priority: .utility) {
            OfflineModelCatalog.load(workspace: workspace, environment: environment)
        }.value
        guard !Task.isCancelled, controls.workingDirectory == workspace else { return }
        offlineCatalog = (workspace, catalog)
    }

    func chooseModel(_ model: ModelOption) async throws {
        guard canChooseModelAndThinking else { throw SessionRPCActionError.workerNotReady }
        if controls.workerPhase == .ready {
            _ = try await setModel(provider: model.provider, modelId: model.modelID)
        } else {
            pendingModelSelection = model
        }
    }

    func chooseThinkingLevel(_ level: ThinkingLevel) async throws {
        guard canChooseModelAndThinking else { throw SessionRPCActionError.workerNotReady }
        if controls.workerPhase == .ready {
            try await setThinkingLevel(level)
        } else {
            pendingThinkingSelection = level
        }
    }

    public func loadAvailableModels() async throws -> [JSONValue] {
        try await request(.getAvailableModels).decodeAvailableModels()
    }

    public func setModel(provider: String, modelId: String) async throws -> JSONValue {
        let command = PiRPCCommand.setModel(provider: provider, modelId: modelId)
        let response = try await request(command, timeout: nil)
        guard let model = response.data, model.objectValue != nil else {
            throw PiRPCDecodeError.missingField("model")
        }
        return model
    }

    public func cycleModel() async throws -> ModelCycleResult? {
        let response = try await request(.cycleModel, timeout: nil)
        guard let data = response.data, !data.isNull else { return nil }
        let result = try response.decodeData(ModelCycleResult.self)
        live.thinkingLevel = result.thinkingLevel
        publish()
        return result
    }

    public func loadAvailableThinkingLevels() async throws -> [ThinkingLevel] {
        try await request(.getAvailableThinkingLevels).decodeAvailableThinkingLevels()
    }

    public func setThinkingLevel(_ level: ThinkingLevel) async throws {
        _ = try await request(.setThinkingLevel(level))
    }

    public func cycleThinkingLevel() async throws -> ThinkingLevel? {
        let response = try await request(.cycleThinkingLevel)
        guard let data = response.data, !data.isNull else { return nil }
        let result = try response.decodeData(ThinkingCycleResult.self)
        live.thinkingLevel = result.level
        publish()
        return result.level
    }

    public func setSteeringMode(_ mode: QueueDeliveryMode) async throws {
        _ = try await request(.setSteeringMode(mode))
    }

    public func setFollowUpMode(_ mode: QueueDeliveryMode) async throws {
        _ = try await request(.setFollowUpMode(mode))
    }

    public func retrieveQueuedText() async throws -> ClearQueueResult {
        guard live.stopRunState == .idle else { throw SessionRPCActionError.sessionBusy }
        return try await request(.clearQueue).decodeClearQueue()
    }

    public func compact(instructions: String? = nil) async throws -> SessionCompactionResult {
        try await request(.compact(customInstructions: instructions), timeout: nil).decodeData(SessionCompactionResult.self)
    }

    public func setAutoCompaction(_ enabled: Bool) async throws {
        _ = try await request(.setAutoCompaction(enabled: enabled))
    }

    public func setAutoRetry(_ enabled: Bool) async throws {
        _ = try await request(.setAutoRetry(enabled: enabled))
    }

    public func abortRetry() async throws {
        _ = try await request(.abortRetry)
    }

    public func replaceWithNewSession(parentSession: String? = nil) async throws {
        try await replaceBinding(.newSession(parentSession: parentSession))
    }

    public func switchSessionInWorker(sessionPath: String) async throws {
        let directory = live.workingDirectory.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        let requestedFile = URL(fileURLWithPath: sessionPath, relativeTo: directory)
        let file = SessionRegistry.canonicalSessionFileURL(requestedFile)
        try await replaceBinding(.switchSession(sessionPath: file.path))
    }

    public func renameSession(_ name: String) async throws {
        _ = try await request(.setSessionName(name: name))
    }

    public func loadForkMessages() async throws -> [ForkMessage] {
        try await request(.getForkMessages).decodeForkMessages()
    }

    public func fork(entryId: String) async throws {
        try await replaceBinding(.fork(entryId: entryId))
    }

    public func cloneCurrentBranch() async throws {
        try await replaceBinding(.clone)
    }

    public func loadCurrentMessages() async throws -> [JSONValue] {
        try await request(.getMessages).decodeData(CurrentMessagesResult.self).messages
    }

    public func loadSessionTree() async throws -> SessionTreeResult {
        try await request(.getTree).decodeData(SessionTreeResult.self)
    }

    var selectedModelLabel: String? {
        modelLabel(provider: selectedModel?["provider"]?.stringValue, id: selectedModel?["id"]?.stringValue)
    }

    private func modelLabel(provider: String?, id: String?) -> String? {
        guard let id else { return nil }
        if let provider { return "\(provider)/\(id)" }
        return id
    }

    private func updateAnsweringModel(from message: JSONValue) {
        guard message["role"]?.stringValue == "assistant",
              let label = modelLabel(provider: message["provider"]?.stringValue, id: message["model"]?.stringValue),
              answeringModel != label else { return }
        answeringModel = label
    }

    private func updateSelectedModel(_ model: JSONValue?) {
        guard selectedModel != model else { return }
        selectedModel = model
        answeringModel = nil
        contextUsage = contextUsage.invalidated(reason: .modelChanged, newSelectedModel: selectedModelLabel)
        contextRevision += 1
    }

    private func resetContext() {
        answeringModel = nil
        selectedModel = nil
        contextUsage = .empty
        contextRevision += 1
    }

    func updateContextUsage() async throws {
        let revision = contextRevision
        let stats = try await refreshSessionStats()
        guard !Task.isCancelled, canRefreshContext, contextRevision == revision else { return }
        contextUsage = ContextUsageSnapshot.empty.updating(from: stats, selectedModel: selectedModelLabel,
                                                           answeringModel: answeringModel)
    }

    public func refreshSessionStats() async throws -> SessionStats {
        try await request(.getSessionStats).decodeSessionStats()
    }

    public func loadSlashCommands() async throws -> [RPCSlashCommand] {
        try await request(.getCommands).decodeCommands()
    }

    public func exportHTML(outputPath: String? = nil) async throws -> ExportHTMLResult {
        try await request(.exportHTML(outputPath: outputPath), timeout: nil).decodeExportHTML()
    }

    private func request(
        _ command: PiRPCCommand, timeout: Duration? = .seconds(8), duringLaunch: Bool = false
    ) async throws -> PiRPCResponse {
        guard let worker, live.workerPhase == .ready, !closing, acceptsWork else {
            throw SessionRPCActionError.workerNotReady
        }
        guard !replacingBinding, duringLaunch || !configuringLaunch else { throw SessionRPCActionError.sessionBusy }
        let response = try await perform(command, on: worker, timeout: timeout)
        apply(.commandResponse(generation: live.generation, command: command, commandId: Self.commandID(), response: response))
        return response
    }

    private func perform(
        _ command: PiRPCCommand, on worker: any PiRPCWorkerClient, timeout: Duration?
    ) async throws -> PiRPCResponse {
        try Task.checkCancellation()
        let id = Self.commandID()
        let generation = live.generation
        let task = Task { try await worker.send(command, timeout: timeout) }
        actionRequests[id] = task
        parkingStateChanged()
        defer {
            actionRequests[id] = nil
            parkingStateChanged()
        }
        let result = await task.result
        guard !closing, live.generation == generation, self.worker?.generation == worker.generation else {
            throw SessionRPCActionError.staleBinding
        }
        let response = try result.get()
        guard response.success else {
            throw SessionRPCActionError.rejected(response.error ?? "Pi rejected \(command.wireType).")
        }
        if response.data?["cancelled"]?.boolValue == true { throw SessionRPCActionError.cancelled }
        return response
    }

    private func replaceBinding(_ command: PiRPCCommand) async throws {
        guard let worker, live.workerPhase == .ready, !closing, acceptsWork else {
            throw SessionRPCActionError.workerNotReady
        }
        guard !configuringLaunch, !replacingBinding, !hasActiveWork, requests.isEmpty, actionRequests.isEmpty,
              live.pendingSubmissionCommandIds.isEmpty, live.blockingDialogs.isEmpty, !live.isReconcilingHistory,
              reportedPendingMessages == 0, live.queue.steering.isEmpty, live.queue.followUp.isEmpty else {
            throw SessionRPCActionError.sessionBusy
        }
        try Task.checkCancellation()
        replacingBinding = true
        defer {
            replacingBinding = false
            parkingStateChanged()
        }
        let receipt: PiRPCResponse
        do {
            receipt = try await perform(command, on: worker, timeout: nil)
        } catch let error as SessionRPCActionError {
            throw error
        } catch {
            await shutdown()
            throw error
        }

        let stateReply: PiRPCResponse
        let forkText: String?
        do {
            _ = try receipt.decodeCancelled()
            if case .fork = command {
                forkText = try receipt.decodeForkResult().text
            } else {
                forkText = nil
            }
            stateReply = try await perform(.getState, on: worker, timeout: .seconds(8))
            let binding = try stateReply.decodeSessionState()
            guard confirmedBinding(binding, for: command) else { throw SessionRPCActionError.unexpectedSession }
        } catch {
            await shutdown()
            throw SessionRPCActionError.unexpectedSession
        }
        if case let .switchSession(path) = command {
            let generation = live.generation
            let workspace = await Task.detached(priority: .userInitiated) {
                Self.recordedWorkspace(forSessionAt: path)
            }.value
            guard !closing, live.generation == generation, self.worker?.generation == worker.generation else {
                throw SessionRPCActionError.staleBinding
            }
            if let workspace { live.workingDirectory = workspace }
        }
        apply(.commandResponse(generation: live.generation, command: .getState, commandId: Self.commandID(), response: stateReply))
        if let forkText, !forkText.isEmpty {
            if live.draftText.isEmpty {
                apply(.updateDraft(forkText))
            } else {
                live.pendingPrefill = forkText
                publish()
            }
        }
    }

    private func confirmedBinding(_ binding: RPCSessionState, for command: PiRPCCommand) -> Bool {
        guard !binding.sessionId.isEmpty else { return false }
        if case let .switchSession(path) = command {
            guard let file = binding.sessionFile else { return false }
            return SessionRegistry.canonicalSessionFileURL(URL(fileURLWithPath: file)).path == path
        }
        return binding.sessionId != live.sessionId
    }

    nonisolated private static func recordedWorkspace(forSessionAt path: String) -> URL? {
        guard let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: 16_384), let end = bytes.firstIndex(of: 10),
              let header = try? JSONDecoder().decode(JSONValue.self, from: bytes.prefix(upTo: end)),
              header["type"]?.stringValue == "session", let cwd = header["cwd"]?.stringValue,
              cwd.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: cwd, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
    }

    private struct ThinkingCycleResult: Decodable {
        let level: ThinkingLevel
    }

    private struct CurrentMessagesResult: Decodable {
        let messages: [JSONValue]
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

    var needsExplicitResume: Bool {
        guard sessionFile != nil else { return false }
        switch workerPhase {
        case .dormant, .closed, .failed:
            return true
        case .starting, .ready, .stopping:
            return false
        }
    }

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
