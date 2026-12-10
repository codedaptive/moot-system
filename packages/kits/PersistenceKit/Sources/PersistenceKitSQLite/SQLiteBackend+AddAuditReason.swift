// SQLiteBackend+AddAuditReason.swift
//
// Adds the `reason` column to an audit table created before the audit DDL
// carried it. CREATE TABLE IF NOT EXISTS never adds a column to a table that
// is already there, so both open and migrate run this step.

import PersistenceKit

extension SQLiteBackend {

    /// Add `reason TEXT` to `_storagekit_audit` when `main` holds that base
    /// table and it has no `reason` column. Does nothing otherwise, so it is
    /// safe to run more than once. Every SQLite error propagates.
    func addAuditReasonIfAbsent() throws {
        let table = "_storagekit_audit"
        guard try mainHasBaseTable(table), try !columnExists(table: table, column: "reason") else { return }
        try connection.exec("ALTER TABLE \(SQLQuoting.identifier(table)) ADD COLUMN \"reason\" TEXT")
    }
}
