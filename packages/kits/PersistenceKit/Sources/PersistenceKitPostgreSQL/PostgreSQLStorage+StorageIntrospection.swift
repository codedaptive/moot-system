// PostgreSQLStorage+StorageIntrospection.swift
//
// PostgreSQLStorage StorageIntrospection conformance.

import Foundation
import SubstrateTypes
import PersistenceKit
@preconcurrency import PostgresNIO
import Logging

// MARK: - StorageIntrospection

extension PostgreSQLStorage: StorageIntrospection {
    /// Capture a point-in-time snapshot of PostgreSQL backend health.
    ///
    /// Sources each field from the PostgreSQL statistics collector:
    /// - logicalSizeBytes: pg_database_size(current_database()) — bytes
    ///   used by the database on disk.
    /// - cacheHitRatio: blks_hit / (blks_hit + blks_read) from
    ///   pg_stat_database — the fraction of block reads served from
    ///   shared_buffers vs. the OS or disk.
    /// - transactionCommitCount / transactionRollbackCount / deadlockCount:
    ///   xact_commit, xact_rollback, deadlocks from pg_stat_database.
    /// - lockContention: any row in pg_locks with granted=false joined to
    ///   the current database indicates a waiting lock.
    public func stats(now: Date) async throws -> StorageStats {
        try await backend.storageStats(now: now)
    }
}
