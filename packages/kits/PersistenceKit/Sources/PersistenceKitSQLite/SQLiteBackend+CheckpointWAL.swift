// SQLiteBackend+CheckpointWAL.swift
//
// The on-demand WAL checkpoint (`Storage.checkpointWAL(mode:)`): its two
// refusals, then one `PRAGMA wal_checkpoint` on the backend's connection.

import PersistenceKit

extension SQLiteBackend {

    /// Refuses before activation and while a transaction is open on this
    /// backend, then runs `PRAGMA wal_checkpoint` in `mode` and returns its
    /// row. It takes no gate and leaves every checkpoint bracket's depth and
    /// threshold as they are.
    ///
    /// The transaction refusal covers another task too: `runTransaction`
    /// holds BEGIN IMMEDIATE across actor suspensions, and a checkpoint run
    /// on the connection inside that transaction would fail in SQLite.
    func checkpointWAL(mode: WalCheckpointMode) throws -> WalCheckpointResult {
        try refuseWriteBeforeActivation(operation: "checkpointWAL")
        if inTransaction {
            throw StorageError.backendError(underlying: "checkpointWAL: a transaction is open on this storage")
        }
        let stmt = try connection.prepare("PRAGMA wal_checkpoint(\(mode == .passive ? "PASSIVE" : "TRUNCATE"))")
        defer { stmt.finalize() }
        _ = try stmt.step()
        return WalCheckpointResult(
            busy: stmt.columnInt64(0) != 0,
            log: Int(stmt.columnInt64(1)),
            checkpointed: Int(stmt.columnInt64(2)))
    }
}
