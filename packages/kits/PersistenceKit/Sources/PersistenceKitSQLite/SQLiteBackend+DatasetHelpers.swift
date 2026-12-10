// SQLiteBackend+DatasetHelpers.swift
//
// Dataset helpers: catalog column names, the PK column and aggregate reads.

import Foundation
import SQLCipher
import PersistenceKit

extension SQLiteBackend {

    // MARK: - Dataset helpers

    /// The column names the catalog holds for a dataset table (PRAGMA
    /// table_info, name at index 1), or nil when the catalog holds no such
    /// table (PRAGMA returns no rows for an absent table). A failure preparing
    /// or stepping the PRAGMA throws `backendError` prefixed "PRAGMA table_info: "
    /// or "PRAGMA table_info query: ", as the Rust port's discovery does, so a
    /// discovery failure is told apart from a later row-SELECT failure.
    func datasetCatalogColumnNames(_ tableName: String) throws -> Set<String>? {
        let stmt: SQLiteStatement
        do {
            stmt = try connection.prepare("PRAGMA table_info(\(SQLQuoting.identifier(tableName)))")
        } catch StorageError.backendError(let underlying) {
            throw StorageError.backendError(underlying: "PRAGMA table_info: \(underlying)")
        }
        defer { stmt.finalize() }
        var names = Set<String>()
        do {
            while try stmt.step() {
                if let name = stmt.columnText(1) { names.insert(name) }
            }
        } catch StorageError.backendError(let underlying) {
            throw StorageError.backendError(underlying: "PRAGMA table_info query: \(underlying)")
        }
        return names.isEmpty ? nil : names
    }

    /// Recover the primary-key column name for a dataset table via PRAGMA
    /// table_info. Returns nil when the table has no explicit PK (rowid
    /// synthetic key).
    ///
    /// PRAGMA table_info columns: cid(0), name(1), type(2), notnull(3),
    /// dflt_value(4), pk(5). The `pk` field is 0 for non-PK columns and
    /// >= 1 for PK columns (the index within a composite PK). Since dataset
    /// PKs are always single-column (spec §1 Non-goals), we return the first
    /// column with pk > 0.
    func pkColumnForDatasetTable(_ tableName: String) throws -> String? {
        let stmt = try connection.prepare("PRAGMA table_info(\(SQLQuoting.identifier(tableName)))")
        defer { stmt.finalize() }
        while try stmt.step() {
            let pkIndex = stmt.columnInt64(5)
            if pkIndex > 0 {
                return stmt.columnText(1)
            }
        }
        return nil
    }

    /// Read one aggregate result value from a statement column without a
    /// schema type hint.
    ///
    /// Uses SQLite's reported column affinity (SQLITE_INTEGER, SQLITE_FLOAT,
    /// SQLITE_TEXT, SQLITE_BLOB, SQLITE_NULL) to determine the TypedValue case.
    /// REAL columns return `.float(Double)` — f64, never f32 — applies the
    /// wire rule for columnStats min/max.
    func readAggregateValue(stmt: SQLiteStatement, index: Int32) -> TypedValue {
        let sqliteType = stmt.columnType(index)
        switch sqliteType {
        case SQLITE_NULL:    return .null
        case SQLITE_INTEGER: return .int(stmt.columnInt64(index))
        case SQLITE_FLOAT:   return .float(stmt.columnDouble(index))
        case SQLITE_TEXT:    return .text(stmt.columnText(index) ?? "")
        case SQLITE_BLOB:    return .blob(stmt.columnBlob(index) ?? Data())
        default:             return .null
        }
    }
}
