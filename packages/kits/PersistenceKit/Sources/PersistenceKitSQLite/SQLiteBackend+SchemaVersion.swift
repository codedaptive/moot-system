// SQLiteBackend+SchemaVersion.swift
//
// The backend's schema version and migrations-ledger reads.

import Foundation
import SQLCipher
import PersistenceKit
import EstateEncryption
import SubstrateTypes

extension SQLiteBackend {
    /// True when `table` already has a column named `column`.
    /// Makes `.addColumn` and `.dropColumn` idempotent (SQLite lacks
    /// ADD COLUMN IF NOT EXISTS and DROP COLUMN IF EXISTS). PRAGMA table_info
    /// returns one row per column; column index 1 is the column name.
    func columnExists(table: String, column: String) throws -> Bool {
        let stmt = try connection.prepare("PRAGMA table_info(\(SQLQuoting.identifier(table)))")
        defer { stmt.finalize() }
        while try stmt.step() {
            if stmt.columnText(1) == column { return true }
        }
        return false
    }

    /// The no-argument `currentSchemaVersion()`: the largest version in the
    /// ledger across every kit.
    func currentSchemaVersion() throws -> Int {
        let stmt = try connection.prepare("SELECT MAX(\"version\") FROM \"_storagekit_migrations\"")
        defer { stmt.finalize() }
        if try stmt.step() {
            return Int(stmt.columnInt64(0))
        }
        return 0
    }

    /// The version recorded for `kitID`, read through `schemaLedgerVersion(for:)`:
    /// 0 when the ledger is absent or holds no row for the kit, the row's version
    /// otherwise. Every error of that read propagates (a failed probe, a ledger
    /// without a `version` column, a stored value that is not an integer), so
    /// `applyMigrations` never replays the ladder over a damaged row.
    func currentSchemaVersion(kitID: String) throws -> Int {
        switch try schemaLedgerVersion(for: kitID) {
        case .absent: return 0
        case .version(let version): return version
        }
    }

    /// What the ledger records for `kitID`; see `Storage.schemaLedgerVersion(for:)`.
    /// `.absent` when `main` has no `_storagekit_migrations` table, otherwise the
    /// strict row read (`strictLedgerVersion`), 0 when the kit has no row. Reads
    /// the catalog and one row only: no write gate, no DDL, no registry change.
    func schemaLedgerVersion(for kitID: String) throws -> SchemaLedgerVersion {
        guard try hasMigrationsLedger() else { return .absent }
        return .version(try strictLedgerVersion(kitID: kitID) ?? 0)
    }

    /// Whether `main.sqlite_master` holds the `_storagekit_migrations` base table.
    /// Probes the catalog (`mainHasBaseTable`) rather than catching a read's error,
    /// so a damaged ledger or a failed read propagates instead of passing for an
    /// absent ledger. NOCASE matches how the engine resolves the name in the ledger
    /// reads.
    private func hasMigrationsLedger() throws -> Bool {
        try mainHasBaseTable("_storagekit_migrations")
    }

    /// Prefix every internal table (`_storagekit_migrations`, `_storagekit_audit`, ...)
    /// carries; `tableExists` refuses names that start with it, compared in
    /// lowercase.
    static let reservedTablePrefix = "_storagekit_"

    /// The ledger row's version for `kitID`, or nil when the kit has no row.
    /// Distinct from `currentSchemaVersion(kitID:)`, which folds "no row" and
    /// "no ledger" into 0; `renameSchemaKit` must tell "no row" apart.
    func ledgerVersion(kitID: String) throws -> Int? {
        let stmt = try connection.prepare("SELECT \"version\" FROM \"_storagekit_migrations\" WHERE \"kit_id\" = ?")
        defer { stmt.finalize() }
        try stmt.bind(.text(kitID), at: 1)
        if try stmt.step() { return Int(stmt.columnInt64(0)) }
        return nil
    }

    /// The ledger row's version for `kitID` as `schemaLedgerVersion(for:)` reads
    /// it (and through it `currentSchemaVersion(kitID:)`, `openExistingSchema`
    /// and `applyMigrations`): nil when the kit has no row, and a thrown
    /// `backendError` only when the row's storage class is not INTEGER. SQLite
    /// keeps text, a real or NULL in an INTEGER column, and
    /// `sqlite3_column_int64` would coerce any of them to a number (text and
    /// NULL to 0), so a damaged row would read as a real version. The storage
    /// class is checked instead; NULL is an error too, because the ledger never
    /// writes a NULL version. An INTEGER row returns exactly the 64-bit integer
    /// stored, the same width `open` and `migrate` write it at.
    private func strictLedgerVersion(kitID: String) throws -> Int? {
        let stmt = try connection.prepare("SELECT \"version\" FROM \"_storagekit_migrations\" WHERE \"kit_id\" = ?")
        defer { stmt.finalize() }
        try stmt.bind(.text(kitID), at: 1)
        guard try stmt.step() else { return nil }
        let storageClass = stmt.columnType(0)
        guard storageClass == SQLITE_INTEGER else {
            let name: String
            switch storageClass {
            case SQLITE_TEXT: name = "TEXT"
            case SQLITE_FLOAT: name = "REAL"
            case SQLITE_BLOB: name = "BLOB"
            case SQLITE_NULL: name = "NULL"
            default: name = "storage class \(storageClass)"
            }
            throw StorageError.backendError(underlying:
                "_storagekit_migrations.version for kit \(kitID) is not an integer: stored as \(name)")
        }
        return Int(stmt.columnInt64(0))
    }
}
