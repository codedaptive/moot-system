// postgresStorageError.swift
//
// Driver error to StorageError mapping.

import Foundation
import PersistenceKit
import SubstrateTypes
@preconcurrency import PostgresNIO
import Logging

/// The `StorageError` a failed statement raises: the typed variant for a
/// server error the table names, else `backendError` with the driver text.
/// `context` and `sql` only label the `backendError` text.
func postgresStorageError(_ error: any Error, context: String, sql: String?) -> StorageError {
    if let storage = error as? StorageError { return storage }
    if let psql = error as? PSQLError, let info = psql.serverInfo,
       let typed = typedPostgresError(
           sqlState: info[.sqlState], message: info[.message], tableName: info[.tableName]) {
        return typed
    }
    let sqlSuffix = sql.map { " sql=\($0)" } ?? ""
    return .backendError(underlying: "\(context): \(error)\(sqlSuffix)")
}
