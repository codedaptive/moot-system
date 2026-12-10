// PostgreSQLStorage+AuditTableExists.swift
//
// `Storage.auditTableExists()` on PostgreSQL. `open` creates
// `_storagekit_audit` before the ladder (SPEC I-7, "Before the ladder"), so this
// answers `true` straight after a successful open.

import PersistenceKit

extension PostgreSQLStorage {
    /// Whether `_storagekit_audit` resolves on the pool as a base or partitioned
    /// table; see `Storage.auditTableExists()`.
    public func auditTableExists() async throws -> Bool {
        try await backend.auditTableExists()
    }
}
