// RowStore.swift
//
// Typed row I/O protocol.

import Foundation
import SubstrateTypes

public protocol RowStore: Sendable {
    func insert(table: String, values: [String: TypedValue]) async throws -> RowHandle
    @discardableResult
    func upsert(table: String, values: [String: TypedValue], conflictColumns: [String]) async throws -> RowHandle
    @discardableResult
    func update(table: String, values: [String: TypedValue], where: StoragePredicate) async throws -> Int
    func delete(table: String, where: StoragePredicate) async throws -> Int
    func query(
        table: String,
        where predicate: StoragePredicate?,
        orderBy: [OrderClause],
        limit: Int?,
        offset: Int?
    ) async throws -> [StorageRow]
    func count(table: String, where predicate: StoragePredicate?) async throws -> Int

    /// Corpus scan that skips rows with a corrupt stored value rather than
    /// failing the entire scan.
    ///
    /// ## When to use
    ///
    /// Use this method for **best-effort corpus scans** (e.g. `allDrawers`,
    /// `drawersIn(wing:)`) where a single corrupt row must not brick the entire
    /// estate. For **point lookups** (single-row fetches by primary key) use
    /// `query(...)`, which is strict: a corrupt value in a point-lookup row is
    /// an unambiguous data-integrity failure and the caller must know about it.
    ///
    /// ## Contract
    ///
    /// Returns `(cleanRows, skippedCount)`. Rows that decode without error
    /// appear in `cleanRows`. Rows that fail with `StorageError.corruptStoredValue`
    /// are counted in `skippedCount` and logged via OSLog. Any other error
    /// (engine failure, connectivity, locking) is re-thrown — those are systemic
    /// failures, not data problems.
    ///
    /// ## Default implementation
    ///
    /// Calls `query(...)` and promotes a top-level `corruptStoredValue` error to
    /// `([], 1)`. The SQLite and PostgreSQL row stores override this to skip
    /// individual corrupt rows without aborting the scan, and every wrapping
    /// row store (`CachingRowStore`, `HashingRowStore`, and the LocusKit and
    /// GeniusLocusKit decorators) forwards it to the store it wraps, so the
    /// default runs only on a store that cannot hold an unreadable value
    /// (InMemory) or a test double.
    func querySkipCorrupt(
        table: String,
        where predicate: StoragePredicate?,
        orderBy: [OrderClause],
        limit: Int?,
        offset: Int?,
        columns: [String]?
    ) async throws -> (rows: [StorageRow], skipped: Int)

    /// Column-projecting query: like `query(...)` but reads ONLY the named
    /// `columns` from the row, leaving every unnamed column absent from the
    /// returned `StorageRow`. A `nil` projection and an empty list are both a
    /// full read (every column; S-171), on every backend.
    ///
    /// This is the no-blob read path: passing the structured/bitmap columns
    /// without the content column means the content blob is never transferred
    /// out of storage — the dense-first candidate-pool load. The returned rows
    /// carry only the projected keys, so a consumer that decodes an absent
    /// column reads the type's empty/default value.
    ///
    /// A non-empty `columns` that names a column the table's declaration does
    /// not carry fails the whole read with `StorageError.undeclaredColumn`
    /// (S-190), in strict and skip-corrupt reads alike; a malformed name fails
    /// as `invalidIdentifier`. Both are decided before any row is read.
    ///
    /// InMemory, SQLite and PostgreSQL override this to genuinely project and
    /// to make that check, and the wrapping stores (`CachingRowStore`,
    /// `HashingRowStore`) forward the projection to their backing store
    /// unchanged, so the backing store's check applies. The protocol-extension
    /// default (RowStore+QueryDefaults.swift) ignores `columns`, makes no declaration check and
    /// performs the full `query(...)`; it serves only a conformer outside this
    /// package that does not override it, and returns a superset of the
    /// requested columns, with no no-blob saving.
    func query(
        table: String,
        where predicate: StoragePredicate?,
        orderBy: [OrderClause],
        limit: Int?,
        offset: Int?,
        columns: [String]?
    ) async throws -> [StorageRow]

    // MARK: - Sync-tagged write paths (CVK-ICLOUD P1-M1, I-10)

    /// Insert a row and stamp the resulting `TableChange` with `origin: .syncApply`.
    ///
    /// Used exclusively by ConvergenceKit's `applyInbound` paths. The `.syncApply`
    /// origin causes ConvergenceKit's outbound observer (`recordOutbound`) to discard
    /// the resulting change notification, preventing the inbound→outbox→push echo loop
    /// that would otherwise cause two live devices to ping-pong forever.
    ///
    /// Default implementation: calls `insert(table:values:)`. Concrete implementations
    /// (`InMemoryRowStore`, `SQLiteRowStore`) override to thread `origin: .syncApply`
    /// through to the backend's `TableChange` construction. `CachingRowStore` overrides
    /// to delegate to `backing.insertSync(...)` so the origin propagates through the chain.
    func insertSync(table: String, values: [String: TypedValue]) async throws -> RowHandle

    /// Upsert a row and stamp the resulting `TableChange` with `origin: .syncApply`.
    ///
    /// See `insertSync` for the rationale. Used by `applyInbound` for all conflict
    /// policies that write via upsert (`.appendOnly`, `.lastWriterWinsByHLC`, `.remoteWins`).
    func upsertSync(
        table: String,
        values: [String: TypedValue],
        conflictColumns: [String]
    ) async throws -> RowHandle

    /// Delete rows and stamp the resulting `TableChange` notifications with `origin: .syncApply`.
    ///
    /// See `insertSync` for the rationale. Used by `applyInbound` for delete events
    /// under `.lastWriterWinsByHLC` and `.remoteWins` conflict policies, and by
    /// `PullCycle` for CloudKit deletion records.
    @discardableResult
    func deleteSync(table: String, where predicate: StoragePredicate) async throws -> Int
}
