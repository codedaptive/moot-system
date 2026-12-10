// PersistenceKitBackend.swift
// Kept whole past 150 lines: its members use the private col(_:), claim(stream:limit:) and listJobs(status:streamID:).
//
// Per QUEUEKIT_SPEC I-3 and B-1 to B-6. Stores jobs in a PersistenceKit
// table. The backend takes any `Storage` instance and uses only the public
// PersistenceKit surface: rowStore for reads and writes,
// transaction(isolation:) for the atomic claim, and
// observer.observe(table:events:) for watch().
//
// Five invariants enforced:
//   1. write() is a bare rowStore.insert, no enclosing transaction (B-1).
//   2. watch() treats the observer event as a wake signal; jobs are
//      read through drainAvailable(limit:), never from TableChange.values (B-3).
//   3. The claim runs at .serializable with a status="new" guard (I-3).
//   4. Indices declared on (status), (status,phys,logical,node),
//      (stream_id,status).
//   5. The table is mutable; appendOnly is never set.
//
// Opening contract (QUEUEKIT_SPEC B-9): before the first read or write on a
// Storage instance, the QueueKit declaration must be registered on THAT
// instance: `PersistenceKitBackend.openSchema(on:)` (which calls
// `storage.open(schema:)`) to create the table, or `storage.openExisting(schema:
// QueueKitSchema.declaration())` to attach to a storage where another opener
// already created it. Declarations are per instance. A row operation on an
// instance without the declaration is refused by PersistenceKit, and QueueKit
// surfaces the refusal as a QueueError (QUEUEKIT_SPEC § 6). A call that reaches
// no row (an empty `writeBatch` or `releaseJobs`, a drain with a limit of zero)
// returns without one and so is not refused.
//
// Error mapping (QUEUEKIT_SPEC § 6): a `StorageError` raised by a storage call
// this backend or QueueCheckpointStore makes never leaves raw. `write` and
// `writeBatch` surface it as `QueueError.writeFailed(underlying:)` carrying the
// StorageError; every other operation, `openSchema(on:)` included, as
// `QueueError.backendUnavailable(detail:)` whose detail is the StorageError's
// description (callers search it, e.g. for "database is locked"). A QueueError
// QueueKit raises itself passes through unchanged, also from inside a
// `storage.transaction` block: every PersistenceKit backend rethrows the
// block's error as thrown. Caller code is not mapped: the error a `watch`
// handler throws, and the error the body of
// `QueueCheckpointStore.withDeferredCheckpoints` throws, propagate exactly as
// thrown, a StorageError included. See `StorageFailure`.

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

public final class PersistenceKitBackend: QueueBackend, @unchecked Sendable {
    public let storage: any Storage

    /// Mount the queue on `storage`. Mounting reads and writes nothing.
    ///
    /// Opening contract (QUEUEKIT_SPEC B-9): before the first read or write,
    /// the QueueKit declaration must be registered on THIS `storage` instance,
    /// either with `openSchema(on:)` to create the table, or with
    /// `storage.openExisting(schema: QueueKitSchema.declaration())` to attach
    /// to a storage where another opener already created it. Declarations are
    /// per instance: one made on another `Storage` over the same file does not
    /// count. A row operation on an instance without the declaration is
    /// refused, and surfaces as a QueueError: `write` and `writeBatch` as
    /// `writeFailed`, everything else as `backendUnavailable`.
    public init(storage: any Storage) {
        self.storage = storage
    }

    /// Declare the QueueKit schema on `storage` (`storage.open(schema:)`),
    /// creating the table and its indices where they are absent. This is the
    /// creating half of the opening contract (see `init(storage:)`); a storage
    /// whose table another opener already created attaches with
    /// `storage.openExisting(schema: QueueKitSchema.declaration())` instead.
    ///
    /// - Throws: `QueueError.backendUnavailable(detail:)` carrying the
    ///   StorageError's description when PersistenceKit refuses the declaration.
    public static func openSchema(on storage: any Storage) async throws {
        try await StorageFailure.asBackendUnavailable {
            try await storage.open(schema: QueueKitSchema.declaration())
        }
    }

    // MARK: - pendingCount (telemetry depth probe)

    /// Count pending jobs (status = "new") across every stream.
    ///
    /// - Throws: `QueueError.backendUnavailable(detail:)` when the read fails,
    ///   never a zero count in its place.
    public func pendingCount() async throws -> Int {
        // COUNT(*) WHERE status = 'new' — single read, no claim. Used by
        // QueueKitTelemetry to snapshot queue depth.
        try await StorageFailure.asBackendUnavailable {
            try await storage.rowStore.count(
                table: queueKitTableName,
                where: .eq(Self.col("status"), .text("new")))
        }
    }

    // MARK: - Stream-scoped drain

    /// Claim at most `limit` pending jobs that belong to `stream`, oldest HLC
    /// first.
    ///
    /// Same bounded serializable claim as `drainAvailable(limit:)`, with
    /// `AND stream_id = ?` on the selection. The `idx_queuekit_stream
    /// (stream_id, status)` index makes the predicate cheap. Only the selected
    /// streams' rows are untouched.
    public func drainAvailable(stream: StreamID, limit: Int) async throws -> [(job: Job, sessionID: SessionID)] {
        try await StorageFailure.asBackendUnavailable {
            try await claim(stream: stream, limit: limit)
        }
    }

    /// Count pending jobs (status = "new") belonging to `stream` only.
    ///
    public func pendingCount(stream: StreamID) async throws -> Int {
        try await StorageFailure.asBackendUnavailable {
            try await storage.rowStore.count(
                table: queueKitTableName,
                where: .and([
                    .eq(Self.col("status"), .text("new")),
                    .eq(Self.col("stream_id"), .text(stream.rawValue)),
                ]))
        }
    }

    // MARK: - drainAvailable (SPEC I-3 / .serializable guarded claim)

    /// Claim at most `limit` pending jobs across every stream, oldest HLC first.
    /// See `claim(stream:limit:)` for the mechanism; a caller that wants the
    /// whole backlog repeats the call until it returns empty.
    ///
    /// - Throws: `QueueError.backendUnavailable(detail:)` when the claim
    ///   transaction fails (both drains), never an empty batch in its place.
    public func drainAvailable(limit: Int) async throws -> [(job: Job, sessionID: SessionID)] {
        try await StorageFailure.asBackendUnavailable {
            try await claim(stream: nil, limit: limit)
        }
    }

    /// The bounded single-session claim behind both drains.
    ///
    /// One `.serializable` transaction: (1) read the first `limit` "new" rows
    /// (of `stream` when given) in HLC order, (2) flip those rows to "cur"
    /// under one fresh batch session with a `status = "new"` guard, in
    /// `InList.chunkSize` id chunks so the bound variable count stays under
    /// SQLite's ceiling, (3) read back, by the same ids, only the rows that now
    /// carry THIS session. Step 3's rows are the claimed jobs (SPEC I-3).
    ///
    /// Why the read-back and not the step-1 rows: the step-1 rows are what was
    /// "new" when this drainer looked, not what it won. A backend that does not
    /// serialize whole transactions lets a second drainer read the same frontier before
    /// either flips it; the guarded flip then gives each row to exactly one
    /// session, and only the read-back by session knows which. Returning the
    /// step-1 rows would hand every racing drainer the whole frontier. The
    /// read-back goes through the id list (primary key), not a bare
    /// `session_id = ?` scan, so it costs O(limit), not O(queue depth).
    ///
    /// The bound is the point: an unbounded claim of a million-job import
    /// holds every job in memory, makes nothing visible until the whole batch
    /// is done, and loses all of it if the process stops. A bounded claim
    /// lands progress every pass and loses at most one batch.
    ///
    /// A StorageError leaves this function raw; both public drains run it
    /// inside `StorageFailure.asBackendUnavailable`.
    private func claim(
        stream: StreamID?, limit: Int
    ) async throws -> [(job: Job, sessionID: SessionID)] {
        guard limit > 0 else { return [] }
        let session = SessionID.mint()
        var guards: [StoragePredicate] = [.eq(Self.col("status"), .text("new"))]
        if let stream {
            guards.append(.eq(Self.col("stream_id"), .text(stream.rawValue)))
        }
        let selection = StoragePredicate.and(guards)
        let claimed = try await storage.transaction(
            isolation: .serializable
        ) { txn -> [(Job, SessionID)] in
            let rows = try await txn.rowStore.query(
                table: queueKitTableName,
                where: selection,
                orderBy: [
                    OrderClause(column: Self.col("physical_time")),
                    OrderClause(column: Self.col("logical_count")),
                    OrderClause(column: Self.col("node_id")),
                ],
                limit: limit, offset: nil)
            guard !rows.isEmpty else { return [] }

            // Every stored id value as read (an empty or non-text id included),
            // so a row whose id does not parse is still claimed and then
            // retired by `decodeClaimed`, never left at the head of the frontier.
            let ids: [TypedValue] = rows.compactMap { $0["id"] }
            try await txn.rowStore.updateIn(
                table: queueKitTableName,
                set: [
                    "status": .text("cur"),
                    "session_id": .text(session.rawValue),
                ],
                column: Self.col("id"),
                values: ids,
                extra: .eq(Self.col("status"), .text("new")))

            // Read back what this session actually won (see the doc comment):
            // a row a concurrent drainer flipped first carries its session,
            // not ours, and is left out.
            let won = try await txn.rowStore.queryIn(
                table: queueKitTableName,
                column: Self.col("id"),
                values: ids,
                extra: .eq(Self.col("session_id"), .text(session.rawValue)))
            // Hand out what decodes; retire what does not (I-6, B-6).
            return try await Self.decodeClaimed(won, session: session, in: txn)
        }
        // HLC ascending (SPEC I-4). Required, not cosmetic: the chunked
        // read-back returns rows in unspecified order.
        return claimed.sorted { $0.0.submittedAt < $1.0.submittedAt }
    }

    // MARK: - Claimed-row decode (QUEUEKIT_SPEC I-6, B-6)

    /// Decode the rows a drain just claimed under `session`, inside the
    /// claim's own transaction. A row that decodes is handed out. A row
    /// refused with `decodingFailed` (for example, extensions text that does
    /// not parse) is already claimed, so it is retired in the same
    /// transaction: `status = "done"`, `signal_status = "blocked"`, no
    /// artifacts, its stored values kept as they are (B-6). The
    /// FilesystemBackend reaches the same end by another route: it renames
    /// the file into `done/` and writes neither a signal file nor a status.
    /// If that rename fails, the file stays in `cur/` after an all-streams
    /// claim, or in `new/` on a stream-scoped drain. This row is never
    /// handed out, a second drain does not see it, and `reclaimInFlight`
    /// (which resets only "cur") cannot re-run it.
    /// The drain does not throw for it (§6, Decode), so one bad row never
    /// strands the batch. The refusal is logged through `RefusedJobLog` with
    /// the escaped job id only, never the stored text.
    private static func decodeClaimed(
        _ rows: [StorageRow], session: SessionID, in txn: any StorageTransaction
    ) async throws -> [(Job, SessionID)] {
        var out: [(Job, SessionID)] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            do {
                out.append((try decodeRow(row), session))
            } catch QueueError.decodingFailed {
                try await retireRefused(row, session: session, in: txn)
            }
        }
        return out
    }

    /// Retire one claimed row the drain refused, guarded on the row's stored
    /// `id` value exactly as read (whatever it holds: an empty or non-text id
    /// is retired too, never left to stop the drain or loop through a
    /// reclaim; SQL NULL is matched with IS NULL), this call's session and
    /// `status = "cur"`, so it touches only the rows this claim took.
    private static func retireRefused(
        _ row: StorageRow, session: SessionID, in txn: any StorageTransaction
    ) async throws {
        let stored = row["id"] ?? .null
        let idGuard: StoragePredicate = stored == .null ? .isNull(col("id")) : .eq(col("id"), stored)
        let retired = try await txn.rowStore.update(
            table: queueKitTableName,
            values: [
                "status": .text("done"),
                "signal_status": .text(ObservationStatus.blocked.rawValue),
                "artifacts": .text("[]"),
            ],
            where: .and([
                idGuard,
                .eq(col("session_id"), .text(session.rawValue)),
                .eq(col("status"), .text("cur")),
            ]))
        // The retire reports what it did (B-6, R-68): zero rows means the
        // guard matched nothing and the row is still in "cur", an anomaly
        // logged at fault level and never as retired. The drain still does not
        // hand the row out. The line names the stored id, escaped, never the
        // stored text.
        var textID: String? = nil
        if case .text(let id) = stored { textID = id }
        RefusedJobLog.write(row: textID, retired: retired > 0)
    }

    // MARK: - completeSession (single-pass batch completion)

    /// Complete EVERY in-flight ("cur") job claimed under `session` in one pass,
    /// flipping them to terminal `status`. Returns the number completed.
    ///
    /// The single-pass counterpart to the session-batched `drainAvailable(limit:)`
    /// claim: a drain worker that claimed a whole batch under one session retires
    /// the whole batch with ONE guarded bulk update instead of N per-job `complete`
    /// calls (each an O(N) predicate scan, so O(N²) per batch). Artifacts are empty:
    /// the batch fast path carries none; a job that needs artifacts uses per-job `complete`.
    ///
    /// Inherent (not on `QueueBackend`): called through the concrete PersistenceKit
    /// handle that QueueKit holds. The guard is status="cur", so any job already
    /// completed individually is untouched, as is a claimed job the drain refused as
    /// undecodable (the claim retired it to "done"/"blocked" before handing the batch out).
    @discardableResult
    public func completeSession(
        _ session: SessionID,
        status: ObservationStatus
    ) async throws -> Int {
        guard status.isTerminal else {
            throw QueueError.invalidTerminalStatus(status)
        }
        let artifactsJSON = try WireFormat.encoder.encode([ArtifactRef]())
        let artifactsText = String(data: artifactsJSON, encoding: .utf8) ?? "[]"
        return try await StorageFailure.asBackendUnavailable {
            try await storage.transaction(isolation: .serializable) { txn -> Int in
                try await txn.rowStore.update(
                    table: queueKitTableName,
                    values: [
                        "status": .text("done"),
                        "signal_status": .text(status.rawValue),
                        "artifacts": .text(artifactsText),
                    ],
                    where: .and([
                        .eq(Self.col("session_id"), .text(session.rawValue)),
                        .eq(Self.col("status"), .text("cur")),
                    ]))
            }
        }
    }

    // MARK: - complete (SPEC B-4 / guarded update inside .serializable)

    /// Move one claimed ("cur") job to "done" with its terminal `status` and
    /// `artifacts`, under a `status = "cur"` guard.
    ///
    /// - Throws: `QueueError.invalidTerminalStatus` for a non-terminal status;
    ///   `QueueError.jobNotFound` when no claimed job carries `jobID`;
    ///   `QueueError.backendUnavailable(detail:)` when the update fails.
    public func complete(
        _ jobID: JobID,
        status: ObservationStatus,
        artifacts: [ArtifactRef]
    ) async throws {
        guard status.isTerminal else {
            throw QueueError.invalidTerminalStatus(status)
        }
        let artifactsJSON = try WireFormat.encoder.encode(artifacts)
        let artifactsText = String(
            data: artifactsJSON, encoding: .utf8) ?? "[]"
        let affected = try await StorageFailure.asBackendUnavailable {
            try await storage.transaction(
                isolation: .serializable
            ) { txn -> Int in
                try await txn.rowStore.update(
                    table: queueKitTableName,
                    values: [
                        "status": .text("done"),
                        "signal_status": .text(status.rawValue),
                        "artifacts": .text(artifactsText),
                    ],
                    where: .and([
                        .eq(Self.col("id"), .text(jobID.rawValue)),
                        .eq(Self.col("status"), .text("cur")),
                    ]))
            }
        }
        if affected == 0 {
            throw QueueError.jobNotFound(jobID)
        }
    }

    // MARK: - reclaimInFlight (crash-recovery primitive)

    /// Reset every in-flight ("cur") job for `stream` back to "new", clearing
    /// the session_id so the next `drainAvailable(stream:limit:)` re-claims and re-drives
    /// them. Returns the count reclaimed.
    ///
    /// SAFETY: call this only after the caller has just acquired the stream's
    /// `DrainLease` via `tryAcquire`. That succeeds when the lease is absent,
    /// expired (heartbeat older than the TTL, 15 s by default), held by an exited
    /// process, or already held by this drainer (the same owner token). Every
    /// has stopped heartbeating, or to this drainer, whose own in-flight jobs go
    /// back to "new". It never takes a "cur" job from under another drainer that
    /// keeps its lease fresh.
    ///
    /// Idempotent + crash-safe: reclaimed jobs land in "new", are re-drained, and
    /// re-ingested. Ingest is content-addressed, so re-processing a reclaimed job is
    /// harmless. Mirrors `FilesystemBackend.reclaimInFlight()` but stream-scoped (the
    /// shared queue carries multiple streams — only reset this stream's "cur" rows,
    /// never another stream's).
    @discardableResult
    public func reclaimInFlight(stream: StreamID) async throws -> Int {
        try await StorageFailure.asBackendUnavailable {
            try await storage.transaction(isolation: .serializable) { txn -> Int in
                try await txn.rowStore.update(
                    table: queueKitTableName,
                    values: [
                        "status": .text("new"),
                        "session_id": .null,
                    ],
                    where: .and([
                        .eq(Self.col("status"), .text("cur")),
                        .eq(Self.col("stream_id"), .text(stream.rawValue)),
                    ]))
            }
        }
    }

    // MARK: - releaseJobs (the drainer's "not now" reply)

    /// Return the named claimed ("cur") jobs to the pending ("new") frontier,
    /// clearing their `session_id`, so the next `drainAvailable(stream:limit:)`
    /// claims them again. Returns the number of rows moved.
    ///
    /// This is the drainer's own "not now" reply: a job whose work could not
    /// be attempted for a transient reason (a busy store) goes back to the
    /// frontier instead of being completed, so it is neither lost nor
    /// terminal. Unlike `reclaimInFlight(stream:)` it needs no lease proof: it
    /// moves only the ids the caller names, and only while they are still
    /// "cur" — a job already completed ("done") or never claimed is untouched,
    /// so a repeated call is a no-op. The HLC columns stay as submitted, so a
    /// released job keeps its original claim order.
    ///
    /// Ids are released in chunks of 500 so the IN list stays under SQLite's
    /// bound-variable limit on a very large drained batch.
    @discardableResult
    public func releaseJobs(_ ids: [JobID]) async throws -> Int {
        // 500 ids per statement: well under SQLite's 999 default variable
        // limit, with room for the `status` bind.
        let chunkSize = 500
        var released = 0
        var start = 0
        while start < ids.count {
            let chunk = ids[start..<min(start + chunkSize, ids.count)]
            released += try await StorageFailure.asBackendUnavailable {
                try await storage.transaction(isolation: .serializable) { txn -> Int in
                    try await txn.rowStore.update(
                        table: queueKitTableName,
                        values: [
                            "status": .text("new"),
                            "session_id": .null,
                        ],
                        where: .and([
                            .eq(Self.col("status"), .text("cur")),
                            .in(Self.col("id"), chunk.map { .text($0.rawValue) }),
                        ]))
                }
            }
            start += chunkSize
        }
        return released
    }

    // MARK: - inFlight / completed

    public func inFlight() async throws -> [Job] {
        try await listJobs(status: "cur", streamID: nil)
    }

    /// Count in-flight jobs (status = "cur") across every stream: one SQL
    /// aggregate, no row is read or decoded.
    public func inFlightCount() async throws -> Int {
        try await StorageFailure.asBackendUnavailable {
            try await storage.rowStore.count(
                table: queueKitTableName,
                where: .eq(Self.col("status"), .text("cur")))
        }
    }

    /// Count in-flight jobs (status = "cur") belonging to `stream`: one SQL
    /// or decoded.
    public func inFlightCount(stream: StreamID) async throws -> Int {
        try await StorageFailure.asBackendUnavailable {
            try await storage.rowStore.count(
                table: queueKitTableName,
                where: .and([
                    .eq(Self.col("status"), .text("cur")),
                    .eq(Self.col("stream_id"), .text(stream.rawValue)),
                ]))
        }
    }

    /// ONE SQL aggregate, so the count is a single snapshot: a concurrent
    /// `reclaimInFlight` (one UPDATE) or one `releaseJobs` chunk (one UPDATE
    /// per 500 ids) is seen either wholly before or wholly after, never half.
    public func outstandingCount() async throws -> Int {
        try await StorageFailure.asBackendUnavailable {
            try await storage.rowStore.count(
                table: queueKitTableName,
                where: .in(Self.col("status"), [.text("new"), .text("cur")]))
        }
    }

    /// Stream-scoped single-snapshot outstanding count (see
    /// `outstandingCount()`).
    public func outstandingCount(stream: StreamID) async throws -> Int {
        try await StorageFailure.asBackendUnavailable {
            try await storage.rowStore.count(
                table: queueKitTableName,
                where: .and([
                    .in(Self.col("status"), [.text("new"), .text("cur")]),
                    .eq(Self.col("stream_id"), .text(stream.rawValue)),
                ]))
        }
    }

    public func completed(streamID: StreamID?) async throws -> [Job] {
        try await listJobs(status: "done", streamID: streamID)
    }

    // MARK: - purgeCompleted (SPEC B-10)

    /// Delete at most `limit` done rows of `stream` submitted before `cutoff`,
    /// oldest submit HLC first, in one serializable transaction. Selecting only
    /// ids also purges refused done/blocked rows without decoding their payloads;
    /// the exact done-status fence preserves retained checkpoints.
    public func purgeCompleted(stream: StreamID, submittedBefore cutoff: Date, limit: Int) async throws -> Int {
        guard limit > 0 else { return 0 }
        return try await StorageFailure.asBackendUnavailable {
            try await storage.transaction(isolation: .serializable) { txn -> Int in
                let ids = try await txn.rowStore.query(
                    table: queueKitTableName,
                    where: .and([
                        .eq(Self.col("status"), .text("done")),
                        .eq(Self.col("stream_id"), .text(stream.rawValue)),
                        .lt(Self.col("physical_time"), .int(EpochMillis.from(cutoff))),
                    ]),
                    orderBy: [
                        OrderClause(column: Self.col("physical_time")),
                        OrderClause(column: Self.col("logical_count")),
                        OrderClause(column: Self.col("node_id")),
                    ],
                    limit: limit, offset: nil, columns: ["id"]
                ).compactMap { $0["id"] }
                guard !ids.isEmpty else { return 0 }
                return try await txn.rowStore.deleteIn(
                    table: queueKitTableName, column: Self.col("id"), values: ids,
                    extra: .and([
                        .eq(Self.col("status"), .text("done")),
                        .eq(Self.col("stream_id"), .text(stream.rawValue)),
                    ]))
            }
        }
    }

    /// Every job of `stream` still owed work: the pending ("new") jobs in HLC
    /// order, then the claimed ("cur") jobs in HLC order. A producer uses it
    /// to see which items already have a job before enqueueing again. Reads
    /// the stream's index
    /// (`idx_queuekit_stream`) and decodes each row, so the cost is the size of
    /// the live frontier, not of the whole queue table.
    public func liveJobs(stream: StreamID) async throws -> [Job] {
        try await listJobs(status: "new", streamID: stream)
            + listJobs(status: "cur", streamID: stream)
    }

    private static func col(_ n: String) -> Column {
        Column(table: queueKitTableName, name: n)
    }

    private func listJobs(
        status: String, streamID: StreamID?
    ) async throws -> [Job] {
        var preds: [StoragePredicate] = [
            .eq(Self.col("status"), .text(status))]
        if let s = streamID {
            preds.append(.eq(Self.col("stream_id"), .text(s.rawValue)))
        }
        let rows = try await StorageFailure.asBackendUnavailable {
            try await storage.rowStore.query(
                table: queueKitTableName,
                where: .all(preds),
                orderBy: [
                    OrderClause(column: Self.col("physical_time")),
                    OrderClause(column: Self.col("logical_count")),
                    OrderClause(column: Self.col("node_id")),
                ],
                limit: nil, offset: nil)
        }
        // Inspection reads skip a row that does not decode (QUEUEKIT_SPEC §6,
        // Decode): it is never listed, and never listed with its extensions
        // replaced. A claimed one was already retired by the drain.
        return rows.compactMap { try? Self.decodeRow($0) }
    }
}
