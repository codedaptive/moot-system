// SQLiteStorage+RepairAuditChronology.swift
//
// Explicit upgrade repair; ordinary schema open does not invoke this path.

import Foundation
import PersistenceKit

extension SQLiteStorage {
    /// Atomically restore legacy audit columns, incomplete HLC tuples and damaged chronology indexes.
    /// Refuses missing invariant columns or any non-INTEGER packed HLC, including NULL, before mutation.
    /// Detects damaged index entries by comparing them with a NOT INDEXED table scan.
    /// Removes packed indexes and normalizes an existing ledger, deterministically using
    /// caller-supplied `now` for unknown instants.
    /// Refuses `now` whose canonical text is `1970-01-01T00:00:00.000Z` with
    /// `invalidConfiguration` before mutation, even on a healthy estate or without a ledger,
    /// so timestamp normalization cannot write the unknown sentinel back.
    /// Owns a BEGIN IMMEDIATE transaction outside a caller transaction; inside one,
    /// releases a savepoint without committing the caller's transaction.
    /// Healthy and repeated calls perform no row writes or schema changes and emit no observer events.
    public func repairAuditChronology(now: Date) async throws -> AuditChronologyRepairReport {
        guard ISO8601.string(from: now) != "1970-01-01T00:00:00.000Z" else {
            throw StorageError.invalidConfiguration(reason: "audit chronology repair now must not format to the epoch sentinel")
        }
        return try await backend.gatedWrite { backend in
            try backend.repairAuditChronology(now: now)
        }
    }
}
