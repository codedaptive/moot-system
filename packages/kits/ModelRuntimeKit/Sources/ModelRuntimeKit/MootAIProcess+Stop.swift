#if os(macOS)
import Darwin
import Foundation

/// Ending the child: a graceful stop or a kill, then a reap bounded by the
/// child's reap deadline.
extension MootAIProcess {
    /// End the child: on purpose (`graceful`: stdin closes and the child exits
    /// on EOF, killed past this child's `graceSeconds`) or at once (SIGKILL,
    /// which a wedged model cannot ignore). After a kill the reap is waited for
    /// up to `reapDeadlineSeconds`; the call returns once the child is reaped or
    /// that deadline passes, so it blocks at most twice `graceSeconds`.
    ///
    /// - Returns: whether the child was reaped (its termination fields are
    ///   readable); false when the kill had not been reaped by the deadline, the
    ///   child still running as far as `reapObservation` can tell. A second call
    ///   on a stopped child waits for nothing and reports the current observation.
    @discardableResult
    func stop(graceful: Bool) -> Bool {
        lock.lock()
        guard !stopped else { lock.unlock(); return hasExited }
        stopped = true
        lock.unlock()
        // Not behind the write queue: a write blocked on a wedged child would hold the close for ever.
        return Self.end(process, stdin: stdin, graceful: graceful, graceSeconds: graceSeconds,
                        reapObservation: reapObservation)
    }

    /// End `process` and close `stdin`, its parent's write end: on purpose
    /// (`graceful`: stdin closes and the child exits on EOF, killed once
    /// `graceSeconds` have passed on a monotonic clock) or at once (SIGKILL,
    /// which a wedged model cannot ignore), then wait up to `graceSeconds`
    /// more for the kill to be reaped. Both kill paths get the one bounded reap.
    ///
    /// - Returns: false only when the kill was not reaped by that deadline.
    @discardableResult
    static func end(_ process: Process, stdin: FileHandle, graceful: Bool, graceSeconds: TimeInterval,
                    reapObservation: @Sendable (Process) -> Bool = { $0.isRunning }) -> Bool {
        var reaped = true
        if process.isRunning {
            if graceful {
                try? stdin.close()
                let deadline = ContinuousClock.now.advanced(by: .seconds(graceSeconds))
                while process.isRunning && ContinuousClock.now < deadline { usleep(10_000) }
                if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            } else {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
            reaped = awaitExit(process, within: graceSeconds, reapObservation: reapObservation)
        }
        try? stdin.close()
        return reaped
    }

    /// Wait up to `seconds` (on a monotonic clock) for `process`, already
    /// ending, to be reaped; true when `reapObservation` reports it no longer
    /// running, false at the deadline. Polls the observation (by default
    /// `isRunning`) instead of calling `waitUntilExit`, which sleeps in the
    /// calling thread's run loop until a wake-up that can be lost on a Swift
    /// concurrency thread: measured, a test process slept there for good with
    /// its child already reaped. The termination fields are readable only after
    /// a true return. The deadline bounds the wait because a killed child stuck
    /// in uninterruptible sleep stays running until the kernel frees it.
    static func awaitExit(_ process: Process, within seconds: TimeInterval,
                          reapObservation: @Sendable (Process) -> Bool = { $0.isRunning }) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while reapObservation(process) {
            guard ContinuousClock.now < deadline else { return false }
            usleep(10_000)
        }
        return true
    }
}
#endif
