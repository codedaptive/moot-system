// PostgreSQLRows.swift
//
// The rows of one statement, failures mapped to StorageError.

import Foundation
import PersistenceKit
import SubstrateTypes
@preconcurrency import PostgresNIO
import Logging

/// The rows of one statement (PERSISTENCEKIT_SPEC B-2c). The server can fail
/// a statement after its first rows are sent: a trigger or a function
/// raising on a later row, or a runtime error in the scan. postgres-nio
/// raises that from the row iterator as a raw `PSQLError`. This sequence
/// maps it through `postgresStorageError`, exactly as `executeParameterized`
/// maps a failure at the start (`duplicateKey`, `appendOnlyViolation`,
/// `backendError`), and marks the transaction whose operation is running,
/// so a pooled read and a read in a block raise the same typed error a write
/// would. Only the iterator's own errors are mapped: an error the caller's
/// loop body raises (a cell that does not decode, a decryption failure) is
/// not a failed statement and does not mark the transaction. A cancellation
/// left part-read, so the block cannot go on as if it had finished) but is
/// rethrown as the `CancellationError` it is, so a caller still sees it as a
/// cancellation.
struct PostgreSQLRows: AsyncSequence {
    typealias Element = PostgresRow

    let base: PostgresRowSequence
    /// The statement text, for the `backendError` label only.
    let sql: String

    struct AsyncIterator: AsyncIteratorProtocol {
        var base: PostgresRowSequence.AsyncIterator
        let sql: String

        mutating func next() async throws -> PostgresRow? {
            do {
                return try await base.next()
            } catch let cancelled as CancellationError {
                PostgreSQLTransactionState.current?.markStatementFailed(
                    StorageError.backendError(underlying: "PG query cancelled while rows streamed sql=\(sql)"))
                throw cancelled
            } catch {
                let failure = postgresStorageError(error, context: "PG query failed while rows streamed", sql: sql)
                PostgreSQLTransactionState.current?.markStatementFailed(failure)
                throw failure
            }
        }
    }

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(base: base.makeAsyncIterator(), sql: sql)
    }
}
