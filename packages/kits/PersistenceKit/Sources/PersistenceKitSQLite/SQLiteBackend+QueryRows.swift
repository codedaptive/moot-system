// SQLiteBackend+QueryRows.swift
//
// The backend's queryRows.

import Foundation
import SQLCipher
import PersistenceKit
import EstateEncryption
import SubstrateTypes

extension SQLiteBackend {
    func queryRows(
        table: String,
        where predicate: StoragePredicate?,
        orderBy: [OrderClause],
        limit: Int?,
        offset: Int?,
        tableSchema: TableDeclaration?,
        columns: [String]?
    ) throws -> [StorageRow] {
        // SQL-identifier injection guard: validate the table
        // name before it is interpolated into the SELECT statement. Mirrors the
        // guard already applied in insertRow/upsertRow/updateRows/deleteRows.
        try validateSQLIdentifier(table)
        // Resolve declared types from the retained schema so typed
        // columns decode to their proper TypedValue case. An explicit
        // tableSchema argument overrides the retained lookup.
        let resolvedSchema = tableSchema ?? tableDeclarations[table]?.table
        // Column projection (no-blob read): a non-nil `columns` list emits an
        // explicit SELECT of exactly those columns, so an unnamed column (e.g.
        // "content") is never read out of SQLite. A nil or empty projection is
        // the full `SELECT *` (S-171).
        //
        // Validation gate: caller-supplied column names are embedded into the
        // SQL SELECT list. Double-quoting is not sufficient protection if a
        // name contains `"` — the quote can escape the double-quote delimiter
        // and alter the query. `validateProjectedColumns` rejects any name that
        // is not a safe SQL identifier ([A-Za-z_][A-Za-z0-9_]*), and then
        // rejects any name the table's declaration does not carry
        // (`undeclaredColumn`, S-190), so SQLite is not asked to resolve an
        // undeclared projected name against a declared table. With SQLite's
        // double-quoted-string fallback enabled, an unknown name can otherwise
        // read as a string literal rather than fail.
        // A table with no declaration has no declared set (nil): the check
        // passes and SQLite answers as it does for any table it holds. The
        // check runs before keyID is added below, so the store's own addition
        // is never checked, and before any SQL is built.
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
            // SQL-identifier injection guard: validate every
            // ORDER BY column name before it is interpolated into the SQL string.
            // Mirrors the column-name guard applied in the predicate compiler.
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
        while try stmt.step() {
            // A cached SELECT is recompiled on step after a schema change.
            let colCount = stmt.columnCount()
            var values: [String: TypedValue] = [:]
            for i in 0..<colCount {
                let name = stmt.columnName(i)
                // readColumn throws StorageError.corruptStoredValue when a
                // TEXT value for a .uuid or .timestamp column cannot be parsed.
                // The error propagates out of queryRows so the caller knows the
                // row is unreadable rather than receiving a silently wrong value.
                values[name] = try readColumn(stmt: stmt, index: i, schema: resolvedSchema, columnName: name, table: table)
            }
            // At-rest decryption seam (mode 2/3): decrypt this table's
            // protected columns when the row carries a key identifier.
            // No-op for mode 1 and for tables with no protected columns.
            var decoded = try decryptedForRead(values, table: table, config: encryptionConfig)
            // Drop the keyID this query added on the caller's behalf, so a
            // projected read returns exactly the columns that were asked for.
            if injectedKeyID { decoded[rowCryptoKeyIDColumn] = nil }
            rows.append(StorageRow(values: decoded))
        }
        return rows
    }
}
