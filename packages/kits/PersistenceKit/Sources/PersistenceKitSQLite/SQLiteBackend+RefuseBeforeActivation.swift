// SQLiteBackend+RefuseBeforeActivation.swift
//
// The admission checks every write runs: the refusals an admitted storage
// gives before `activate()`, then the retry of a pending synchronous restore
// (`retryPendingSynchronousRestore(operation:)`).

import PersistenceKit

extension SQLiteBackend {

    /// The refusal text every pre-activation check uses.
    private func notActivated(_ operation: String) -> StorageError {
        StorageError.backendError(underlying: "admitted storage is not activated; call activate() before \(operation)")
    }

    /// Refuses `operation` with `backendError` while the storage is admitted and
    /// not yet activated, then retries a pending synchronous restore, refusing
    /// with `backendError` when it fails. Every gated write, transaction start,
    /// both checkpoint brackets and `checkpointWAL` call this.
    func refuseWriteBeforeActivation(operation: String) throws {
        if openPhase == .admitted { throw notActivated(operation) }
        try retryPendingSynchronousRestore(operation: operation)
    }

    /// Refuses `operation` with `backendError` while the storage is admitted and
    /// not yet activated. The operations that reopen the file or change its journal
    /// (maintenance, geometry normalization) call this; SQLite would not refuse
    /// their reopen and WAL switch. Then, as for a write, a pending synchronous
    /// restore is retried, refusing with `backendError` when it fails.
    func refuseSetupChangeBeforeActivation(operation: String) throws {
        switch openPhase {
        case .ordinary, .activated:
            try retryPendingSynchronousRestore(operation: operation)
        case .admitted:
            throw notActivated(operation)
        }
    }
}
