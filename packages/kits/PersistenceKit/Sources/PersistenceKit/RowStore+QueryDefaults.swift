// RowStore+QueryDefaults.swift
//
// Protocol defaults of the RowStore convenience, projecting and skip-corrupt
// queries.

import Foundation
import SubstrateTypes

public extension RowStore {
    func query(table: String, where predicate: StoragePredicate? = nil) async throws -> [StorageRow] {
        try await query(table: table, where: predicate, orderBy: [], limit: nil, offset: nil)
    }

    /// Default projection: ignore `columns` and perform a full read. The full
    /// row is a superset of any projection. This default does not check
    /// `columns` against any declaration, so it never throws
    /// `undeclaredColumn`; the in-package stores all override it, and only an
    /// override makes that check and realizes the no-blob transfer saving.
    func query(
        table: String,
        where predicate: StoragePredicate?,
        orderBy: [OrderClause],
        limit: Int?,
        offset: Int?,
        columns: [String]?
    ) async throws -> [StorageRow] {
        try await query(
            table: table, where: predicate,
            orderBy: orderBy, limit: limit, offset: offset)
    }

    /// Default skip-corrupt implementation: calls `query(...)` with the given
    /// projection and promotes a top-level `StorageError.corruptStoredValue`
    /// error to `([], 1)`. The SQLite and PostgreSQL row stores override this
    /// for per-row skip-and-log behaviour; wrapping row stores forward it.
    func querySkipCorrupt(
        table: String,
        where predicate: StoragePredicate?,
        orderBy: [OrderClause],
        limit: Int?,
        offset: Int?,
        columns: [String]?
    ) async throws -> (rows: [StorageRow], skipped: Int) {
        do {
            let rows = try await query(
                table: table, where: predicate,
                orderBy: orderBy, limit: limit, offset: offset, columns: columns)
            return (rows, 0)
        } catch StorageError.corruptStoredValue {
            // Promote: the whole-query abort becomes a skip-and-empty-result.
            // The SQLite and PostgreSQL row stores override this for per-row
            // skip-and-log behaviour.
            return ([], 1)
        }
    }
}
