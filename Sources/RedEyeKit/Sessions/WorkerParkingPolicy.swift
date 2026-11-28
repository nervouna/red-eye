import Foundation

public struct WorkerParkingPolicy: Sendable {
    public let idleGracePeriod: Duration

    public init(idleGracePeriod: Duration = .seconds(300)) {
        self.idleGracePeriod = max(.zero, idleGracePeriod)
    }

    public func isEligible(_ state: SessionState, isDisplayed: Bool, keepLive: Bool, hasPendingRequests: Bool) -> Bool {
        !isDisplayed && !keepLive && !hasPendingRequests &&
            state.sessionFile != nil && !state.isEphemeral && state.workerPhase == .ready && state.runPhase == .idle &&
            state.queue.steering.isEmpty && state.queue.followUp.isEmpty && state.queue.localUnsentDuringCompaction.isEmpty &&
            !state.tools.values.contains(where: \.isActive) && state.directShellCommandId == nil &&
            state.pendingSubmissionCommandIds.isEmpty && !state.isReconcilingHistory &&
            state.pendingReconciliationCommandId == nil && state.stopRunState == .idle && state.blockingDialogs.isEmpty
    }
}
