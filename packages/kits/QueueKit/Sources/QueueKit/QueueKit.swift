// QueueKit.swift
//
// Public facade per QUEUEKIT_SPEC § 1 (signatures in QUEUEKIT_INTERFACE § 3).
// Four permanent method names (send, drain, watch, reply) that delegate to a
// mounted backend.
//
// QueueKit.init(root:hlcGenerator:) creates the maildir directories on
// disk and prunes stale tmp files per SPEC B-7 when the
// FilesystemBackend is in use.

import Foundation
// ─────────────────────────────────────────────────────────────────
// DO NOT REIMPLEMENT SUBSTRATE MATH.
//
// Substrate primitives (SimHash, Hamming, HLC, and the rest) live in
// SubstrateTypes, SubstrateKernel, and SubstrateML. The inventory is in
// docs/engineering/HARNESS_REFERENCE.md.
// ─────────────────────────────────────────────────────────────────
import SubstrateTypes

public final class QueueKit: Sendable {
    public let backend: any QueueBackend
    public let root: URL?

    /// Rolling latency window for drain percentile telemetry, guarded by a
    /// lock (`QueueLatencyWindowBox`). Concurrent drain() calls on one
    /// QueueKit instance are legitimate — the encode worker and the discrete
    /// import worker drain their streams on the shared per-estate queue
    /// concurrently — so the window must be thread-safe.
    private let latencyWindow = QueueLatencyWindowBox()

    /// Estate tag for queue.* telemetry metrics. Set to the estate UUID string
    /// by the composition layer (e.g. GeniusLocusKit when mounting QueueKit for
    /// an estate). Defaults to "unknown" so telemetry fires even when not set —
    /// callers should wire this at mount time.
    /// nonisolated(unsafe): set once before any drain() calls, never written
    /// again during concurrent use.
    nonisolated(unsafe) public var estateTag: String = "unknown"

    /// Mount the filesystem backend at `root`. Creates the maildir
    /// subdirectories (`maildirSubdirs`) if absent (SPEC § 6, Directory
    /// setup). Scans `tmp/` and removes any file older than the stale
    /// threshold.
    public init(
        root: URL,
        hlcGenerator: HLCGenerator
    ) throws {
        self.root = root
        let backend = try FilesystemBackend(
            root: root, hlcGenerator: hlcGenerator)
        self.backend = backend
        try Self.cleanStaleTmpFiles(root: root)
    }

    /// Mount an explicit backend. Used for PersistenceKitBackend and for
    /// tests.
    public init(backend: any QueueBackend, root: URL? = nil) {
        self.backend = backend
        self.root = root
    }

    // MARK: - The four public methods (SPEC B-1 to B-4)

    public func send(_ job: Job) async throws {
        try await backend.write(job)
    }

    /// Enqueue a batch of jobs in one pass — the bulk counterpart of `send`. Routes to
    /// the backend's `writeBatch`, which for the filesystem backend writes all
    /// files and fsyncs `new/` ONCE instead of per job. Used by the bulk reindex.
    @discardableResult
    public func send(batch jobs: [Job]) async throws -> Int {
        try await backend.writeBatch(jobs)
    }

    /// Claim at most `limit` pending jobs (all streams), oldest first, and
    /// report telemetry. Callers that want the whole backlog repeat until the
    /// result is empty.
    public func drain(limit: Int) async throws -> [(job: Job, sessionID: SessionID)] {
        // SPEC I-8: sanctioned infrastructure clock read (drain telemetry timing).
        let start = Date().timeIntervalSince1970
        let result = try await backend.drainAvailable(limit: limit)
        // SPEC I-8: sanctioned infrastructure clock read (drain telemetry timing).
        let now = Date().timeIntervalSince1970
        await reportQueueStats(
            backend: backend,
            drained: result,
            drainStart: start,
            now: now,
            estateTag: estateTag,
            window: latencyWindow
        )
        return result
    }

    /// Drain at most `limit` of the jobs belonging to `stream`.
    ///
    /// Routes to the backend's `drainAvailable(stream:limit:)`, which on
    /// PersistenceKitBackend uses the `(stream_id, status)` index (one
    /// predicated bulk UPDATE) and on FilesystemBackend decodes-and-filters
    /// `new/`. Telemetry mirrors `drain(limit:)`: same estate tag, same latency
    /// window, drain count reflects only this stream's jobs.
    public func drain(stream: StreamID, limit: Int) async throws -> [(job: Job, sessionID: SessionID)] {
        // SPEC I-8: sanctioned infrastructure clock read (drain telemetry timing).
        let start = Date().timeIntervalSince1970
        let result = try await backend.drainAvailable(stream: stream, limit: limit)
        // SPEC I-8: sanctioned infrastructure clock read (drain telemetry timing).
        let now = Date().timeIntervalSince1970
        await reportQueueStats(
            backend: backend,
            drained: result,
            drainStart: start,
            now: now,
            estateTag: estateTag,
            window: latencyWindow
        )
        return result
    }

    public func watch(
        handler: @escaping @Sendable (Job, SessionID) async throws -> Void
    ) async throws {
        try await backend.watch(handler: handler)
    }
}
