import Foundation
import Observation

public struct SameWorkingTreeWarning: Equatable, Sendable {
    public let session: SessionHandle
    public let sessionName: String?
    public let workingDirectory: URL
}

public struct SessionsNeedingInput: Equatable, Sendable {
    public let next: SessionHandle?
    public let count: Int
}

public struct QuitConfirmationSummary: Equatable, Sendable {
    public let activeRuns: Int
    public let unsentDrafts: Int
}

@MainActor
@Observable
public final class SessionRegistry {
    public static let shared = SessionRegistry()

    public private(set) var sessions: [SessionHandle: SessionCoordinator] = [:]
    public private(set) var orderedHandles: [SessionHandle] = []
    public private(set) var displayedHandles: Set<SessionHandle> = []
    @ObservationIgnored private let workerFactory: SessionCoordinator.WorkerFactory?
    @ObservationIgnored private let parkingPolicy: WorkerParkingPolicy
    @ObservationIgnored private var parkTimers: [SessionHandle: Task<Void, Never>] = [:]
    @ObservationIgnored private var displayedByWindow: [UUID: SessionHandle] = [:]
    @ObservationIgnored private var previousHandles: Set<SessionHandle> = []
    @ObservationIgnored private var shuttingDown = false

    public init(parkingPolicy: WorkerParkingPolicy = WorkerParkingPolicy(), workerFactory: SessionCoordinator.WorkerFactory? = nil) {
        self.parkingPolicy = parkingPolicy
        self.workerFactory = workerFactory
    }

    deinit {
        for timer in parkTimers.values { timer.cancel() }
    }

    public static func canonicalSessionFileURL(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func canonicalDirectory(_ url: URL) -> URL {
        URL(fileURLWithPath: canonicalSessionFileURL(url).path, isDirectory: true)
    }

    public func coordinator(
        for handle: SessionHandle,
        workingDirectory: URL? = nil,
        draftText: String = "",
        executableURL: URL? = nil
    ) -> SessionCoordinator {
        if let existing = sessions[handle] { return existing }
        let coordinator = SessionCoordinator(
            state: SessionState(handle: handle, workingDirectory: workingDirectory, draftText: draftText),
            executableURL: executableURL,
            workerFactory: workerFactory
        )
        coordinator.registry = self
        sessions[handle] = coordinator
        orderedHandles.append(handle)
        return coordinator
    }

    public func coordinator(forSessionFile sessionFile: URL) -> SessionCoordinator? {
        let canonical = Self.canonicalSessionFileURL(sessionFile)
        for handle in orderedHandles {
            guard let coordinator = sessions[handle], let existingFile = coordinator.librarySummary.file else { continue }
            if Self.canonicalSessionFileURL(existingFile) == canonical { return coordinator }
        }
        return nil
    }

    @discardableResult
    public func openSavedSession(
        sessionFile: URL,
        workingDirectory: URL,
        executableURL: URL? = nil
    ) -> SessionCoordinator {
        let canonicalFile = Self.canonicalSessionFileURL(sessionFile)
        let session = coordinator(forSessionFile: canonicalFile) ?? coordinator(
            for: SessionHandle(), workingDirectory: workingDirectory, executableURL: executableURL
        )
        selectSession(session.state.handle)
        session.resumeSavedSession(sessionFile: canonicalFile, workingDirectory: workingDirectory)
        return session
    }

    public func selectSession(_ handle: SessionHandle) {
        setDisplayedSessions([handle])
    }

    public func setDisplayedSession(_ handle: SessionHandle, forWindow windowID: UUID) {
        displayedByWindow[windowID] = handle
        setDisplayedSessions(Set(displayedByWindow.values))
    }

    public func unregisterWindow(_ windowID: UUID) {
        guard displayedByWindow.removeValue(forKey: windowID) != nil else { return }
        setDisplayedSessions(Set(displayedByWindow.values))
    }

    public func setDisplayedSessions(_ handles: Set<SessionHandle>) {
        guard handles != displayedHandles else { return }
        previousHandles.formUnion(displayedHandles.subtracting(handles))
        previousHandles.subtract(handles)
        let changed = displayedHandles.symmetricDifference(handles)
        displayedHandles = handles
        for handle in changed { updateParking(for: handle) }
    }

    public func handleMemoryPressure() async {
        await parkBackgroundWorkers(orderedHandles)
    }

    public func sameWorkingTreeConflicts(for handle: SessionHandle, workingDirectory: URL) -> [SameWorkingTreeWarning] {
        let directory = Self.canonicalDirectory(workingDirectory)
        return orderedHandles.compactMap { other in
            guard other != handle, let session = sessions[other], session.hasActiveWork,
                  let workspace = session.state.workingDirectory, Self.canonicalDirectory(workspace) == directory else { return nil }
            return SameWorkingTreeWarning(session: other, sessionName: session.state.sessionName, workingDirectory: directory)
        }
    }

    public func nextSessionNeedingInput(excluding handle: SessionHandle? = nil) -> SessionsNeedingInput {
        let waiting = orderedHandles.filter { other in
            guard other != handle, !displayedHandles.contains(other), let session = sessions[other] else { return false }
            return session.librarySummary.status == .needsInput
        }
        return SessionsNeedingInput(next: waiting.first, count: waiting.count)
    }

    public func chooseExecutable(_ url: URL) {
        for session in sessions.values { session.chooseExecutable(url) }
    }

    public var hasUnsentDrafts: Bool { sessions.values.contains(where: Self.hasDraft) }

    public func quitConfirmationSummary() -> QuitConfirmationSummary {
        QuitConfirmationSummary(
            activeRuns: sessions.values.count(where: \.hasActiveWork),
            unsentDrafts: sessions.values.count(where: Self.hasDraft)
        )
    }

    private static func hasDraft(_ session: SessionCoordinator) -> Bool {
        !session.attachments.isEmpty || !session.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func shutdownAllWorkers() async {
        shuttingDown = true
        let timers = Array(parkTimers.values)
        parkTimers.removeAll()
        for timer in timers { timer.cancel() }
        await withTaskGroup(of: Void.self) { group in
            for session in sessions.values where session.ownsWorker {
                group.addTask { await session.shutdown() }
            }
        }
        for timer in timers { await timer.value }
    }

    var permitsLaunch: Bool { !shuttingDown }

    func prepareToLaunch(_ handle: SessionHandle) async {
        if !displayedHandles.contains(handle) {
            if displayedByWindow.isEmpty { selectSession(handle) }
            else { setDisplayedSessions(Set(displayedByWindow.values).union([handle])) }
        }
        let previous = previousHandles
        previousHandles.removeAll()
        await parkBackgroundWorkers(previous)
    }

    func updateParking(for handle: SessionHandle) {
        guard canPark(handle) else {
            parkTimers.removeValue(forKey: handle)?.cancel()
            return
        }
        guard parkTimers[handle] == nil else { return }
        let grace = parkingPolicy.idleGracePeriod
        parkTimers[handle] = Task { [weak self] in
            do { try await Task.sleep(for: grace) } catch { return }
            guard let self else { return }
            parkTimers[handle] = nil
            await parkIfEligible(handle)
        }
    }

    private func canPark(_ handle: SessionHandle) -> Bool {
        guard !shuttingDown, let session = sessions[handle] else { return false }
        return session.isEligibleToPark(using: parkingPolicy, isDisplayed: displayedHandles.contains(handle))
    }

    private func parkIfEligible(_ handle: SessionHandle) async {
        guard let session = sessions[handle], !displayedHandles.contains(handle) else { return }
        if canPark(handle) {
            parkTimers.removeValue(forKey: handle)?.cancel()
            await session.parkWorker()
        } else {
            await session.waitForParking()
        }
    }

    private func parkBackgroundWorkers(_ handles: some Sequence<SessionHandle>) async {
        await withTaskGroup(of: Void.self) { group in
            for handle in handles {
                group.addTask { [self] in await parkIfEligible(handle) }
            }
        }
    }
}
