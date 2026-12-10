#if os(macOS)
import Foundation
import os

/// One request's round trip: readying the child, loading its package, pacing
/// it by slot, resending it after a death or a GPU-first restart, and turning
/// its answer into a result or the caller's error.
extension MootAIChild {
    /// One request about `model` (a model id, a package id or a hosted model's
    /// name; nil for one that takes no slot), built by `build` from its request
    /// id, with its answer. `packageID` names a package the request needs
    /// loaded first. An answered request with no error that `answersWork`
    /// resets the breaker's count.
    ///
    /// - Throws: `CancellationError` when the task is cancelled (a request
    ///   already in the child runs to its deadline-bounded answer, which is
    ///   dropped: the child is shared, so it is not killed);
    ///   `RuntimeFailure.unavailableBackend` while the breaker is open; the
    ///   answer's `RuntimeFailure` by name; `MootAIFailure` for every other
    ///   failure: `previousChildNotExited` when the start finds a killed child
    ///   still unreaped, and `answered` with the wire code of an error answer.
    public func exchange(model: String?, packageID: String? = nil, timeoutSeconds: TimeInterval, answersWork: Bool,
                         _ build: @Sendable (UInt64) -> MootAIProtocol.Request) async throws
        -> MootAIProtocol.Response {
        try await served(model: model, packageID: packageID, timeoutSeconds: timeoutSeconds,
                         answersWork: answersWork, build).response
    }

    /// `exchange`, with the launch serial of the child that answered: the
    /// child is started inside the exchange, so only the answer says which one
    /// holds what the request loaded. `check` turns the final answer into a
    /// result or the caller's error: `checked` unless the caller names another.
    func served(model: String?, packageID: String? = nil, timeoutSeconds: TimeInterval, answersWork: Bool,
                check: (MootAIProtocol.Response) throws -> MootAIProtocol.Response = checked,
                _ build: @Sendable (UInt64) -> MootAIProtocol.Request) async throws
        -> (response: MootAIProtocol.Response, serial: UInt64) {
        var deaths = 0
        var restartedFor: Set<String> = []
        while true {
            try Task.checkCancellation()
            try await readyChild()
            if let packageID, !childPackages.contains(packageID) {
                guard packages[packageID] != nil else { throw RuntimeFailure.unsupportedPackage }
                try await ensureLoaded(packageID)
                continue
            }
            // No free slot on the model's chip: wait for an answer to free one. With nothing in
            // flight the count is stale (no answer is coming), so the request goes and the child decides.
            if let model, let unit = unit(of: model), (free[unit] ?? Self.slotsPerChip) <= 0, !inFlight.isEmpty {
                waitingForSlot += 1
                defer { waitingForSlot -= 1 }
                await waitForChange()
                continue
            }
            let sentTo = launches
            switch await send(build, model: model, packageID: packageID, timeoutSeconds: timeoutSeconds,
                              answersWork: answersWork) {
            case .answered(let response):
                if response.errorCode == "noSlot" {
                    if !inFlight.isEmpty { await waitForChange() } else { try await Task.sleep(for: .milliseconds(50)) }
                    continue
                }
                if response.errorCode == "waiting", let model,
                   let value = response.loadState?.first(where: { $0.model == model })?.gpuFirstValue,
                   restartedFor.insert(value).inserted {
                    gpuFirst.insert(value)
                    restartDue = true
                    Self.log.notice("mootai: \(model, privacy: .public) is waiting on the Neural Engine; restarting with --gpu-first \(value, privacy: .public)")
                    continue
                }
                return (try check(response), sentTo)
            case .died(let reason):
                deaths += 1
                if deaths >= Self.attempts {
                    throw MootAIFailure.inferenceFailed("mootai child died twice on one request: \(reason)")
                }
            case .protocolFault(let reason):
                throw MootAIFailure.malformedResponse("mootai answered out of protocol: \(reason)")
            case .timedOut:
                throw MootAIFailure.timedOut("mootai request deadline exceeded")
            case .cancelled:
                throw CancellationError()
            }
        }
    }

    /// A response's error as the caller's error; the response itself when it
    /// has none. A named `RuntimeFailure` is thrown as itself (an unknown name
    /// is `malformedResponse`); any other error answer is `answered`, with its
    /// wire code and text, for the caller's kit to map.
    static func checked(_ response: MootAIProtocol.Response) throws -> MootAIProtocol.Response {
        guard let error = response.error else { return response }
        if let name = response.runtimeFailure {
            guard let failure = MootAIProtocol.runtimeFailure(named: name) else {
                throw MootAIFailure.malformedResponse("mootai named an unknown runtime failure")
            }
            throw failure
        }
        throw MootAIFailure.answered(code: response.errorCode, message: error)
    }

    /// `checked` for a classify or generate run of `packageID`. The child's final
    /// `resourceDenied` beside errorCode `waiting` (after any GPU-first restart and
    /// resend) is the engine refusing the model: thrown as `ModelEngineRefusal`, so
    /// the runtime manager drops the backend. A `resourceDenied` with no errorCode
    /// (the child's own admission refusal) is no refusal and stays `resourceDenied`.
    static func checkedRun(packageID: String, _ response: MootAIProtocol.Response) throws
        -> MootAIProtocol.Response {
        if let error = response.error, response.errorCode == "waiting",
           let name = response.runtimeFailure, MootAIProtocol.runtimeFailure(named: name) == .resourceDenied {
            throw ModelEngineRefusal(model: packageID, reason: error)
        }
        return try checked(response)
    }

    /// The chip `model`'s requests run on, from the latest load states; nil
    /// when not yet known (the child places it) or while it is waiting or off.
    func unit(of model: String) -> ModelComputeUnit? {
        guard let status = states[model], status.state == .running || status.state == .runningLower else { return nil }
        return status.unit
    }
}
#endif
