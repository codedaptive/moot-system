#if os(macOS)
import Foundation

/// One frame each way: a request written with its watchdog, and an answer
/// matched to its request by id.
extension MootAIChild {
    /// Write one request to the running child and wait for how it ends.
    func send(_ build: @Sendable (UInt64) -> MootAIProtocol.Request, model: String?, packageID: String?,
              timeoutSeconds: TimeInterval, answersWork: Bool) async -> Outcome {
        guard let child else { return .died("no child") }
        let id = nextRequestID
        nextRequestID &+= 1
        useGeneration &+= 1
        let unit = model.flatMap { unit(of: $0) }
        if let unit { free[unit] = (free[unit] ?? Self.slotsPerChip) - 1 }
        let request = build(id)
        let serial = launches
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                inFlight[id] = InFlight(continuation: continuation, packageID: packageID, unit: unit,
                                        answersWork: answersWork, child: serial)
                child.write(request) { [weak self] error in
                    Task { await self?.childEnded(serial: serial, reason: "write failed: \(error)", pipeEnded: true) }
                }
                inFlight[id]?.watchdog = Task { [weak self] in
                    guard (try? await Task.sleep(for: .milliseconds(Int(min(timeoutSeconds, 86_400 * 2) * 1000)))) != nil
                    else { return }
                    await self?.watchdog(id, serial: serial)
                }
            }
        } onCancel: {
            Task { await self.abandon(id) }
        }
    }

    /// A cancelled caller stops waiting; its request, if the child has it, answers into nothing.
    func abandon(_ id: UInt64) {
        guard let continuation = inFlight[id]?.continuation else { return }
        inFlight[id]?.continuation = nil
        continuation.resume(returning: .cancelled)
    }

    func watchdog(_ id: UInt64, serial: UInt64) {
        guard let entry = inFlight[id], entry.child == serial else { return }
        inFlight[id] = nil
        entry.continuation?.resume(returning: .timedOut)
        childEnded(serial: serial, reason: "request \(id) outlived its watchdog", pipeEnded: false)
    }

    /// One frame from child `serial`.
    func received(_ response: MootAIProtocol.Response, serial: UInt64) {
        guard serial == launches, let child else { return }
        guard response.protocolVersion == MootAIProtocol.version else {
            // A mootai of another build: its refusal names its own version.
            childEnded(serial: serial, reason: "protocol \(response.protocolVersion), not "
                       + "\(MootAIProtocol.version): \(response.error ?? "no error given")",
                       pipeEnded: false, protocolFault: true)
            return
        }
        guard let entry = inFlight.removeValue(forKey: response.requestID) else {
            childEnded(serial: serial, reason: "answered request \(response.requestID), which is not in flight",
                       pipeEnded: false, protocolFault: true)
            return
        }
        // A load made in the child is this process's model too: its placement
        // goes into this process's record for the status.
        for placement in response.placements ?? [] { ModelPlacements.shared.record(placement) }
        if let slots = response.slots {
            free = [.neuralEngine: slots.neuralEngine, .gpu: slots.gpu, .cpu: slots.cpu]
        } else if let unit = entry.unit {
            free[unit] = (free[unit] ?? 0) + 1
        }
        for status in response.loadState ?? [] { states[status.model] = status }
        entry.watchdog?.cancel()
        child.answers += 1
        if entry.answersWork, response.error == nil { deathsInARow = 0 }
        if child.answers >= limits.maximumRequests { restartDue = true }
        entry.continuation?.resume(returning: .answered(response))
        wake()
        if inFlight.isEmpty { scheduleIdleReap() }
    }
}
#endif
