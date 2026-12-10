// SQLiteBackend+QueryDatasetRows.swift
//
// Reading a dataset's rows after checking a projection.

import Foundation
import SQLCipher
import PersistenceKit

extension SQLiteBackend {

    // MARK: queryDatasetRows

    /// For a non-empty projection, discover and check the dataset's catalog
    /// columns, then read rows in one synchronous actor-isolated call, so another
    /// operation on this backend cannot change the table between check and read.
    ///
    /// The caller validates identifiers before this call. Nil or empty columns
    /// skip discovery and the declaration check; an absent table has no declared
    /// set, so the row SELECT supplies its not-found error.
    func queryDatasetRows(
        table tableName: String,
        where predicate: StoragePredicate?,
        orderBy: [OrderClause],
        limit: Int?,
        offset: Int?,
        columns: [String]?
    ) throws -> [StorageRow] {
        if let columns, !columns.isEmpty {
            try validateProjectedColumns(
                table: tableName,
                columns: columns,
                declared: try datasetCatalogColumnNames(tableName)
            )
        }
        // The row path handles predicate compilation and projection.
        // `tableSchema: nil` lets `readColumn` infer types from SQLite affinity
        // (INTEGER→.int, REAL→.float(Double), TEXT→.text, BLOB→.blob).
        return try queryRows(
            table: tableName,
            where: predicate,
            orderBy: orderBy,
            limit: limit,
            offset: offset,
            tableSchema: nil,
            columns: columns
        )
    }
}
