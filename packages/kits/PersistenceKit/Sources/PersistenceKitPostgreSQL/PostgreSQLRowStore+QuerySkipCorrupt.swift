// PostgreSQLRowStore+QuerySkipCorrupt.swift
//
// PostgreSQLRowStore lenient corpus scan.

import Foundation
import PersistenceKit
import SubstrateTypes
@preconcurrency import PostgresNIO
import Logging

extension PostgreSQLRowStore {

    /// Lenient corpus scan: the same SELECT as `query(..., columns:)`, decoded
    /// row by row. A row with a value that does not decode (`decodeRow` raises
    /// `StorageError.corruptStoredValue`) is skipped, counted and logged, and
    /// every readable row is returned, as the SQLite backend does
    /// (PERSISTENCEKIT_SPEC § lenient scan). Any other error, including a
    /// decryption failure, is rethrown: those are systemic, not one bad row.
    /// Only the projected columns are decoded, so a corrupt value in an
    /// unselected column neither skips its row nor counts. Serves the
    /// transaction view too, through `withConnection`.
    func querySkipCorrupt(
        table: String,
        where predicate: StoragePredicate?,
        orderBy: [OrderClause],
        limit: Int?,
        offset: Int?,
        columns: [String]?
    ) async throws -> (rows: [StorageRow], skipped: Int) {
        let statement = try await selectStatement(
            table: table, where: predicate, orderBy: orderBy, limit: limit, offset: offset,
            projection: columns)
        let _sql = statement.sql
        let _bindings = statement.bindings
        let _columns = statement.columns
        let _injectedKeyID = statement.injectedKeyID
        let _encConfig = backend.encryptionConfig
        let _table = table
        return try await withConnection { conn in
            let pgRows = try await conn.executeParameterized(_sql, bindings: _bindings, logger: Logger(label: "pg.row.query"))
            var out: [StorageRow] = []
            var skipped = 0
            // Every row is drained from the stream, skipped or not, so the
            // connection goes back to the pool with no rows left unread.
            for try await row in pgRows {
                let values: [String: TypedValue]
                do {
                    values = try decodeRow(row, columns: _columns, table: _table)
                } catch StorageError.corruptStoredValue(let t, let c, let detail) {
                    logPostgresSkippedRow(table: t, column: c, detail: detail)
                    skipped += 1
                    continue
                }
                var decoded = try decryptedForRead(values, table: _table, config: _encConfig)
                // Drop the keyID the SELECT added on the caller's behalf, so the
                // row carries exactly the columns that were asked for.
                if _injectedKeyID { decoded[rowCryptoKeyIDColumn] = nil }
                out.append(StorageRow(values: decoded))
            }
            return (out, skipped)
        }
    }
}
