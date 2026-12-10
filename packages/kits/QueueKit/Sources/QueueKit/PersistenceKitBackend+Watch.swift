// PersistenceKitBackend+Watch.swift
//
// The observer-woken watch loop.

import Foundation
// ─────────────────────────────────────────────────────────────────
// DO NOT REIMPLEMENT SUBSTRATE MATH.
//
// Substrate primitives (SimHash, Hamming, HLC, and the rest) live in
// SubstrateTypes, SubstrateKernel, and SubstrateML. The inventory is in
// docs/engineering/HARNESS_REFERENCE.md.
// ─────────────────────────────────────────────────────────────────
import SubstrateTypes
import PersistenceKit

extension PersistenceKitBackend {
    // MARK: - watch (SPEC B-3 / observer wake)

    public func watch(
        handler: @escaping @Sendable (Job, SessionID) async throws -> Void
    ) async throws {
        // Cancellation (SPEC B-3): a CancellationError that reaches here while
        // this Task is cancelled is the normal end of the watch, so `watch`
        // returns. It typically comes from the handler awaiting a cancellable
        // call such as `Task.sleep`. Every other error propagates, including a
        // CancellationError raised while the Task is NOT cancelled: that one is
        // the handler's own error, not a stop request.
        do {
            try await watchUntilCancelledOrFailed(handler: handler)
        } catch is CancellationError where Task.isCancelled {
            return
        }
    }

    /// The watch loop behind `watch`: rethrows every error, cancellation included.
    private func watchUntilCancelledOrFailed(
        handler: @escaping @Sendable (Job, SessionID) async throws -> Void
    ) async throws {
        let stream = storage.observer.observe(
            table: queueKitTableName, events: [.insert])
        // Drain anything already present BEFORE awaiting events, so a job
        // enqueued between mount and this subscription is not stranded as status
        // "new" (its insert event predates the observe() above and would otherwise be lost).
        try await Self.drainUntilEmpty(self, handler)
        for await _ in stream {
            // Event payload is wake-only (SPEC B-3).
            // Re-read through drainAvailable() — and keep draining until the
            // queue is empty. Draining-until-empty (not once-per-event) is what
            // makes watch LOAD-robust: under a burst the observer may coalesce
            // inserts (fewer events than rows) or a wake may be dropped while a
            // serializable claim contends with concurrent inserts; a once-per-
            // event drain would then strand the rows whose wake was coalesced
            // away. Re-draining until empty on every wake guarantees no
            // committed job is left behind.
            try await Self.drainUntilEmpty(self, handler)
        }
    }

    /// Drain the queue repeatedly until a pass claims nothing, handing every
    /// claimed job to `handler`. The loop absorbs coalesced/dropped observer
    /// wakes (see `watchUntilCancelledOrFailed`). A claim error or a handler
    /// error propagates and ends `watch` with that error, except the cancellation
    /// `watch` treats as a normal return (SPEC B-3).
    private static func drainUntilEmpty(
        _ backend: PersistenceKitBackend,
        _ handler: @escaping @Sendable (Job, SessionID) async throws -> Void
    ) async throws {
        while true {
            // A claim/read failure must PROPAGATE, not collapse to an empty
            // batch: `(try? ...) ?? []` would make a backend fault look like
            // "queue empty" and end the drain pass silently, stranding
            // committed jobs. Throwing ends the
            // pass loudly, and `watch` rethrows it, ending the watch.
            let batch = try await backend.drainAvailable(limit: QueueClaim.defaultBatchLimit)
            if batch.isEmpty { return }
            for pair in batch {
                try await handler(pair.0, pair.1)
            }
        }
    }
}
