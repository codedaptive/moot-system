// SQLiteBackend+Activate.swift
//
// The backend side of `SQLiteStorage.activate()`.

import PersistenceKit

extension SQLiteBackend {

    /// See `SQLiteStorage.activate()`.
    func activate() throws {
        switch openPhase {
        case .ordinary, .activated:
            return
        case .admitted:
            guard !inTransaction else {
                throw StorageError.backendError(underlying: "activate() cannot run inside a transaction block")
            }
            do {
                try connection.runDeferredSetup()
            } catch {
                // Put the admission guards back, so a failed activation leaves a
                // storage that still writes nothing and does not checkpoint on close.
                try? connection.exec("PRAGMA query_only = 1;")
                try? connection.setNoCheckpointOnClose(true)
                throw error
            }
            openPhase = .activated
        }
    }
}
