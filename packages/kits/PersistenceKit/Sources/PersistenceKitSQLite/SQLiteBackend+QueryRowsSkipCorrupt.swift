// SQLiteBackend+QueryRowsSkipCorrupt.swift
//
// The backend's queryRowsSkipCorrupt.

import Foundation
import SQLCipher
import PersistenceKit
import EstateEncryption
import SubstrateTypes

extension SQLiteBackend {
    /// SQLite-cursor-level skip-corrupt scan.
    ///
    /// Iterates the result set row by row; when `readColumn` returns a
    /// `.corruptStoredValue` error (e.g. a `+58432-...` poison timestamp that
    /// `ISO8601DateFormatter` cannot parse back), the row is logged via OSLog
    /// and skipped. Any other error (engine failure, locking) is re-thrown.
    ///
    /// Point lookups use strict `queryRows` — a corrupt value in a point-lookup
    /// row is an unambiguous data-integrity failure and the caller must know.
    /// Corpus scans (all drawers, wing scans) use this method so one bad row
    /// does not brick the entire estate.
    func queryRowsSkipCorrupt(
        table: String,
        where predicate: StoragePredicate?,
        orderBy: [OrderClause],
        limit: Int?,
        offset: Int?,
        columns: [String]?
    ) throws -> (rows: [StorageRow], skipped: Int) {
        // SQL-identifier injection guard: validate the table
        // name before it is interpolated. Mirrors queryRows and all write paths.
        try validateSQLIdentifier(table)
        let resolvedSchema = tableDeclarations[table]?.table
        // The same projection check queryRows runs: malformed names fail as
        // `invalidIdentifier`, a name the table's declaration does not carry
        // fails as `undeclaredColumn` (S-190). The whole scan fails; no row is
        // skipped or counted for it. It runs before keyID is added below and
        // before SQL is built. A table with no declaration passes (nil set).
        try validateProjectedColumns(
            table: table, columns: columns ?? [],
            declared: resolvedSchema?.projectableColumnNames)
        // Key-identifier augmentation: `decryptedForRead` cannot open a
        // sealed value without the row's keyID, and a caller's projection
        // has no reason to know that. When the projection reads a protected
        // column on an encrypting estate but omits keyID, SELECT it anyway
        // and strip it from the row below — the caller's projection contract
        // is unchanged, and the seam gets what it needs. Without this a
        // projected read returns ciphertext bytes silently, because .blob is
        // a legal TypedValue that a decoder reads as an absent string.
        let injectedKeyID = rowCryptoProjectionNeedsKeyID(
            table: table, columns: columns, config: encryptionConfig)
        let projection: String
        if let columns, !columns.isEmpty {
            let selected = injectedKeyID ? columns + [rowCryptoKeyIDColumn] : columns
            projection = selected.map { "\"\($0)\"" }.joined(separator: ", ")
        } else {
            projection = "*"
        }
        var sql = "SELECT \(projection) FROM \(SQLQuoting.identifier(table))"
        var bindings: [TypedValue] = []
        if let predicate {
            // compile throws — predicate column names are validated
            // inside the compiler.
            let compiled = try SQLitePredicateCompiler.compile(predicate)
            sql += " WHERE \(compiled.sql)"
            bindings = compiled.bindings
        }
        if !orderBy.isEmpty {
            // SQL-identifier injection guard: validate ORDER
            // BY column names before interpolation. Mirrors queryRows.
            let parts = try orderBy.map { clause -> String in
                try validateSQLIdentifier(clause.column.name)
                let dir = clause.direction == .ascending ? "ASC" : "DESC"
                return "\"\(clause.column.name)\" \(dir)"
            }
            sql += " ORDER BY " + parts.joined(separator: ", ")
        }
        if let limit { sql += " LIMIT \(limit)" }
        if let offset, offset > 0 { sql += " OFFSET \(offset)" }

        // prepareCached: SQL for a given (table, shape) is identical across a
        // bulk loop — parse once, replay from the connection's statement cache
        // (best-practices §5; the per-row re-parse was a measured 50k-import
        // hot spot). finalize() on a cached statement resets it for reuse.
        let stmt = try connection.prepareCached(sql)
        defer { stmt.finalize() }
        for (i, v) in bindings.enumerated() {
            try stmt.bind(v, at: Int32(i + 1))
        }

        var rows: [StorageRow] = []
        var skipped = 0

        while try stmt.step() {
            let colCount = stmt.columnCount()
            var values: [String: TypedValue] = [:]
            var rowIsCorrupt = false
            for i in 0..<colCount {
                let name = stmt.columnName(i)
                do {
                    values[name] = try readColumn(
                        stmt: stmt, index: i,
                        schema: resolvedSchema, columnName: name, table: table)
                } catch StorageError.corruptStoredValue(let t, let c, let s) {
                    // Log and mark row as corrupt; break out of the column loop
                    // and continue to the next row.
                    sqliteConnectionLog.warning(
                        "[queryRowsSkipCorrupt] Skipping corrupt row in table '\(t, privacy: .public)' (column='\(c, privacy: .public)' storedText='\(s, privacy: .public)'). Row skipped until repaired."
                    )
                    skipped += 1
                    rowIsCorrupt = true
                    break
                } catch {
                    throw error // systemic failure — re-throw
                }
            }
            if rowIsCorrupt { continue }
            // At-rest decryption seam: decrypt this table's protected columns
            // when the row carries a key identifier. No-op for Plaintext mode
            // and for tables with no protected columns.
            var decoded = try decryptedForRead(values, table: table, config: encryptionConfig)
            // Drop the keyID this query added on the caller's behalf, so a
            // projected read returns exactly the columns that were asked for.
            if injectedKeyID { decoded[rowCryptoKeyIDColumn] = nil }
            rows.append(StorageRow(values: decoded))
        }
        return (rows, skipped)
    }

    // At-rest per-row encryption seam: the write/read seam
    // (`encryptedForWrite` / `decryptedForRead` / `assertContentKeyIDInvariant`)
    // lives in PersistenceKit core (encryptedForWrite.swift, decryptedForRead.swift,
    // assertContentKeyIDInvariant.swift) so the SQLite and
    // PostgreSQL backends share one byte-compatible implementation. The call
    // sites (insertRow / upsertRow / updateRows / queryRows /
    // queryRowsSkipCorrupt) invoke it with this backend's `encryptionConfig`
    // and the table they are operating on — the seam selects protected
    // columns per table, so the table name is a required argument, not a
    // label for the error message.
}
