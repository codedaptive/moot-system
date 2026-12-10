// PostgresConnection+Execute.swift
//
// Helpers for executing SQL against a PostgresConnection with
// our TypedValue bindings.

import Foundation
import PersistenceKit
import SubstrateTypes
@preconcurrency import PostgresNIO
import Logging

extension PostgresConnection {

    /// Run one unparameterized statement (transaction control, DDL, a kit's
    /// custom migration SQL) and read its result to the end through
    /// `PostgreSQLRows`, so a failure the server reports while rows stream
    /// is raised mapped too, never left unread on the connection (SPEC B-2c).
    func executeSimple(_ sql: String, logger: Logger) async throws {
        let rows: PostgreSQLRows
        do {
            rows = PostgreSQLRows(
                base: try await self.query(PostgresQuery(unsafeSQL: sql), logger: logger), sql: sql)
        } catch {
            let failure = postgresStorageError(error, context: "PG exec failed", sql: sql)
            // Inside a transaction's operation the failed statement marks it
            // (PERSISTENCEKIT_SPEC B-2c): the server aborted the transaction.
            PostgreSQLTransactionState.current?.markStatementFailed(failure)
            throw failure
        }
        for try await _ in rows {}
    }

    /// Run one parameterized statement and return its rows. A failure before
    /// the mapped `StorageError` and mark the block's transaction
    /// (PERSISTENCEKIT_SPEC B-2c).
    func executeParameterized(_ sql: String, bindings: [TypedValue], logger: Logger) async throws -> PostgreSQLRows {
        var query = PostgresQuery(unsafeSQL: sql)
        do {
            query.binds = try makeBindings(bindings)
        } catch {
            // A bind refused here (JSON that is not UTF-8) fails before anything
            // reaches the server. It still marks the block's transaction, so the
            // block ends the way it does in the Rust port (SPEC B-2c, B-21).
            let failure = postgresStorageError(error, context: "PG bind failed", sql: sql)
            PostgreSQLTransactionState.current?.markStatementFailed(failure)
            throw failure
        }
        do {
            return PostgreSQLRows(base: try await self.query(query, logger: logger), sql: sql)
        } catch {
            let failure = postgresStorageError(error, context: "PG query failed", sql: sql)
            // As in `executeSimple`: a failed statement marks its transaction.
            PostgreSQLTransactionState.current?.markStatementFailed(failure)
            throw failure
        }
    }

    /// Run a `... RETURNING 1` statement and return how many rows it handed
    /// back: the number of rows it changed (PERSISTENCEKIT_SPEC B-5). The
    /// on a row, such as the append-only trigger); `PostgreSQLRows` maps that
    /// as a failure at the start is mapped. Draining the rows also leaves the
    /// connection ready for its next statement.
    func executeCountingReturnedRows(_ sql: String, bindings: [TypedValue], logger: Logger) async throws -> Int {
        var count = 0
        for try await _ in try await executeParameterized(sql, bindings: bindings, logger: logger) { count += 1 }
        return count
    }

    /// Drain a mutation's RETURNING key column before reporting any changes.
    /// Count every row, including rows whose key cannot identify an observer change.
    /// `columns` are the table's declared columns, which decide whether an
    /// integer key cell identifies its row.
    func executeReturningRowKeys(
        _ sql: String, bindings: [TypedValue], table: String,
        columns: [ColumnDeclaration], keyColumn: String, primaryKey: [String], logger: Logger
    ) async throws -> (count: Int, keys: [RowKey]) {
        var count = 0
        var keys: [RowKey] = []
        let integerKey = RowKeyDerivation.isIntegerKey(primaryKey: primaryKey, columns: columns)
        for try await row in try await executeParameterized(sql, bindings: bindings, logger: logger) {
            count += 1
            guard let value = try returnedKeyValue(
                row.makeRandomAccess()[keyColumn], integerKey: integerKey, table: table, column: keyColumn),
                let key = PostgreSQLRowKey.returned(primaryKey: primaryKey, columns: columns, value: value)
            else { continue }
            keys.append(key)
        }
        return (count, keys)
    }

    /// Decode a RETURNING key cell that can identify its row: a UUID, text,
    /// or, when `integerKey` (one key column declared `.int`), an INT2, INT4
    /// or INT8. A custom-DDL integer key may be narrower than the INT8 the
    /// emitted DDL uses, so these widen to `Int64` here rather than through
    /// `decodeCell`. Every other server type, NULL among them, is nil and
    /// emits no change.
    private func returnedKeyValue(
        _ cell: PostgresRandomAccessRow.Element, integerKey: Bool, table: String, column: String
    ) throws -> TypedValue? {
        if cell.dataType == .uuid { return try decodeCell(cell, type: .uuid, table: table, column: column) }
        if postgresServerTypes(readAs: .text).contains(cell.dataType) {
            return try decodeCell(cell, type: .text, table: table, column: column)
        }
        guard integerKey, [PostgresDataType.int2, .int4, .int8].contains(cell.dataType) else { return nil }
        do {
            return try cell.decode(Int64?.self, context: .default).map(TypedValue.int)
        } catch {
            throw StorageError.corruptStoredValue(
                table: table, column: column, storedText: "postgres read failed: decode error as int")
        }
    }

    /// Drain an update's declared columns and key before reporting changes.
    /// A strict payload decode refusal cannot undo the write: retain its key
    func executeReturningUpdatedRows(
        _ sql: String, bindings: [TypedValue], table: String,
        columns: [ColumnDeclaration], keyColumn: String, primaryKey: [String], logger: Logger
    ) async throws -> (count: Int, changes: [TableChange]) {
        var count = 0
        var changes: [TableChange] = []
        let integerKey = RowKeyDerivation.isIntegerKey(primaryKey: primaryKey, columns: columns)
        for try await row in try await executeParameterized(sql, bindings: bindings, logger: logger) {
            count += 1
            guard let value = try returnedKeyValue(
                row.makeRandomAccess()[keyColumn], integerKey: integerKey, table: table, column: keyColumn),
                let key = PostgreSQLRowKey.returned(primaryKey: primaryKey, columns: columns, value: value)
            else { continue }
            var values = try? decodeRow(row, columns: columns, table: table)
            // A declared key column keeps the read decoder's value; only a key
            // the declaration lacks (a probed physical row_id) uses its server type.
            if !columns.contains(where: { $0.name == keyColumn }) {
                values?[keyColumn] = value
            }
            changes.append(TableChange(table: table, event: .update, rowKey: key, values: values))
        }
        return (count, changes)
    }

    /// Run a statement whose rows the caller does not use, reading its result
    /// to the end so a failure the server reports after the statement starts
    /// is raised (mapped, and marking the block's transaction) rather than
    /// left unread on the connection.
    func executeDrained(_ sql: String, bindings: [TypedValue], logger: Logger) async throws {
        for try await _ in try await executeParameterized(sql, bindings: bindings, logger: logger) {}
    }
}
