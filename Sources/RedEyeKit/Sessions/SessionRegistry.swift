import Foundation
import Observation

@MainActor
@Observable
public final class SessionRegistry {
    public static let shared = SessionRegistry()

    public private(set) var sessions: [SessionHandle: SessionCoordinator] = [:]
    public private(set) var orderedHandles: [SessionHandle] = []
    @ObservationIgnored private let workerFactory: SessionCoordinator.WorkerFactory?

    public init(workerFactory: SessionCoordinator.WorkerFactory? = nil) {
        self.workerFactory = workerFactory
    }

    public static func canonicalSessionFileURL(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    public func coordinator(
        for handle: SessionHandle,
        workingDirectory: URL? = nil,
        draftText: String = "",
        executableURL: URL? = nil
    ) -> SessionCoordinator {
        if let existing = sessions[handle] {
            return existing
        }
        let coordinator = SessionCoordinator(
            state: SessionState(
                handle: handle,
                workingDirectory: workingDirectory,
                draftText: draftText
            ),
            executableURL: executableURL,
            workerFactory: workerFactory
        )
        sessions[handle] = coordinator
        orderedHandles.append(handle)
        return coordinator
    }

    public func coordinator(forSessionFile sessionFile: URL) -> SessionCoordinator? {
        let canonical = Self.canonicalSessionFileURL(sessionFile)
        for handle in orderedHandles {
            guard let coordinator = sessions[handle],
                  let existingFile = coordinator.state.sessionFile else {
                continue
            }
            if Self.canonicalSessionFileURL(existingFile) == canonical {
                return coordinator
            }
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
        if let existing = coordinator(forSessionFile: canonicalFile) {
            if Self.shouldResume(existing.state.workerPhase) {
                existing.resumeSavedSession(sessionFile: canonicalFile, workingDirectory: workingDirectory)
            }
            return existing
        }
        let handle = SessionHandle()
        let coordinator = coordinator(
            for: handle,
            workingDirectory: workingDirectory,
            executableURL: executableURL
        )
        coordinator.resumeSavedSession(sessionFile: canonicalFile, workingDirectory: workingDirectory)
        return coordinator
    }

    public func chooseExecutable(_ url: URL) {
        for session in sessions.values {
            session.chooseExecutable(url)
        }
    }

    public var hasUnsentDrafts: Bool {
        sessions.values.contains { !$0.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func shouldResume(_ phase: WorkerPhase) -> Bool {
        switch phase {
        case .dormant, .closed, .failed:
            true
        case .starting, .ready, .stopping:
            false
        }
    }
}
