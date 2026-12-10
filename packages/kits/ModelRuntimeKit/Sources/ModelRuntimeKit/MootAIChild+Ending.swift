#if os(macOS)
import Foundation
import os

/// A child the parent did not choose to end: its log line, its count toward
/// the breaker, its crash report, and its requests in flight.
extension MootAIChild {
    /// End child `serial`, which the parent did not choose to end, log why,
    /// count it toward the breaker, and resend its requests in flight, or,
    /// after a `protocolFault`, fail them unsent. A child that crashed by
    /// itself while it held packages' requests reports those packages to
    /// `onChildDeath`.
    ///
    /// The kill is reaped within the child's reap deadline. A child still
    /// unreaped then is recorded as pending (`recordPendingReap`) and keeps the
    /// memory probe's identity; this call does not wait for it, so the actor is
    /// released and the requests in flight are resolved as for any other death.
    func childEnded(serial: UInt64, reason: String, pipeEnded: Bool, protocolFault: Bool = false) {
        guard serial == launches, let child else { return }
        let process = child.process
        // Sampled before the parent's own kill below, which would make every
        // child look signalled: a child that ended by itself has exited, or is
        // about to, once its pipe failed.
        let endedByItself = pipeEnded && Self.hasEnded(process, within: 1)
        let reaped = child.stop(graceful: false)
        let crashed: Bool
        if reaped {
            let how = process.terminationReason == .uncaughtSignal ? "signal" : "exit status"
            Self.log.error("mootai child \(process.processIdentifier, privacy: .public) ended (\(how, privacy: .public) \(process.terminationStatus, privacy: .public)): \(reason, privacy: .public)")
            // After the kill and reap above: the child is gone, so nothing is read for it.
            memory.detach()
            crashed = endedByItself && process.terminationReason == .uncaughtSignal
                && Self.crashSignals.contains(process.terminationStatus)
        } else {
            // Foundation raises when `terminationReason` or `terminationStatus` is read on a
            // process that is still running, so neither is read here. An unreaped child was
            // killed by us, so it cannot be a self-crash we observed: no crash attribution.
            Self.log.error("mootai child \(process.processIdentifier, privacy: .public) ended (not yet reaped \(child.reapDeadlineSeconds, privacy: .public) s after its kill): \(reason, privacy: .public)")
            crashed = false
            recordPendingReap(child, serial: serial)
        }
        self.child = nil
        childPackages = []
        deathsInARow += 1
        lastDeath = uptime()
        let ended = inFlight
        inFlight = [:]
        if crashed {
            for packageID in Set(ended.values.compactMap(\.packageID)).sorted() {
                if let descriptor = packages[packageID]?.descriptor { onChildDeath?(descriptor) }
            }
        }
        for entry in ended.values {
            entry.watchdog?.cancel()
            entry.continuation?.resume(returning: protocolFault ? .protocolFault(reason) : .died(reason))
        }
        wake()
    }

    /// Whether `process` has ended, waiting up to `seconds` (on a monotonic
    /// clock) for it: a child whose pipe just failed is usually still being
    /// reaped. The mootai child samples this before attributing an engine crash.
    static func hasEnded(_ process: Process, within seconds: TimeInterval) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int(seconds * 1000)))
        while process.isRunning, ContinuousClock.now < deadline { usleep(10_000) }
        return !process.isRunning
    }
}
#endif
