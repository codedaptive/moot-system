// PostgreSQLStorage+Transaction.swift
//
// PostgreSQLStorage transactions.

import Foundation
import SubstrateTypes
import PersistenceKit
@preconcurrency import PostgresNIO
import Logging

extension PostgreSQLStorage {

    public func transaction<T: Sendable>(
        isolation: IsolationLevel,
        _ block: @Sendable (any StorageTransaction) async throws -> T
    ) async throws -> T {
        // Decorators (PERSISTENCEKIT_SPEC B-2a): when the public row store is a
        // `CachingRowStore`, the block receives its transaction view over the
        // transaction's own row store (its connection), and every present
        // cache entry is evicted when the block ends, committed or rolled back.
        let caching = rowStore as? CachingRowStore
        do {
            let result = try await backend.transaction(isolation: isolation) { txn in
                try await block(caching?.transactionView(of: txn) ?? txn)
            }
            await caching?.invalidateAllPresent()
            return result
        } catch {
            await caching?.invalidateAllPresent()
            throw error
        }
    }
}
