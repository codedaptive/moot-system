#if os(macOS)
import Foundation

/// What the child hosts, and what it reports about itself.
extension MootAIChild {
    /// The number of children started so far: each one loads its models
    /// afresh, so a runtime re-verifies its package after a new one.
    public func childLaunches() -> UInt64 { launches }

    /// The requests written to the child and not yet answered (tests and diagnostics).
    func requestsInFlight() -> Int { inFlight.count }

    /// Requests waiting specifically for a free slot, not for loads or restarts.
    /// Exists for tests; production does not read this count (S-361).
    func requestsWaitingForSlot() -> Int { waitingForSlot }

    /// Whether a child is present, without touching its idle timer or generation.
    /// Exists for tests; production does not read this observation (S-361).
    func isRunning() -> Bool { child != nil }

    /// The pid of the previous child whose reap is still pending past its
    /// deadline, or nil when none is (tests and diagnostics). A pending child
    /// seen to exit on this call is cleared first (`confirmPendingReap`).
    func unreapedProcessID() -> pid_t? {
        confirmPendingReap()
        return pendingReap?.processID
    }

    /// Host `hosting` from the next start on. A change while a child runs
    /// restarts it once its requests in flight have answered.
    public func host(_ change: (inout MootAIHosting) -> Void) {
        var next = hosting
        change(&next)
        guard next != hosting else { return }
        hosting = next
        if child != nil { restartDue = true }
    }

    /// The hosting in force.
    public func currentHosting() -> MootAIHosting { hosting }

    /// The child's latest answer about its models and chips, asked with a
    /// `health` request; nil when no child runs (none is started to answer, and
    /// a killed child still being reaped is not running).
    public func health() async -> MootAIHealth? {
        guard child != nil else { return nil }
        guard let response = try? await exchange(model: nil, timeoutSeconds: 30, answersWork: false, { id in
            .init(protocolVersion: MootAIProtocol.version, requestID: id, health: .init())
        }) else { return nil }
        return MootAIHealth(slots: response.slots, loadStates: response.loadState ?? [],
                            residentBytes: memory.residentBytes())
    }
}
#endif
