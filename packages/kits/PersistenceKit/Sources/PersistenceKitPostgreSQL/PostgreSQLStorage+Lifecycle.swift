// PostgreSQLStorage+Lifecycle.swift
//
// PostgreSQLStorage open, registration, table probes and close.

import Foundation
import SubstrateTypes
import PersistenceKit
@preconcurrency import PostgresNIO
import Logging

extension PostgreSQLStorage {

    /// Apply `schema`, evicting this storage's present-read cache on success or failure.
    /// Emits no `TableChange`; a first open's cache is empty, so eviction is a no-op.
    public func open(schema: SchemaDeclaration) async throws {
        let caching = rowStore as? CachingRowStore
        do {
            // Validate all SQL identifiers, then the kit ID, before any SQL runs.
            // The backend publishes each committed hop's layout, then the full schema on success.
            try schema.validateTableNames()
            try await backend.open(schema: schema)
            await caching?.invalidateAllPresent()
        } catch {
            await caching?.invalidateAllPresent()
            throw error
        }
    }

    /// Wait for a known number of observed changes to finish evicting the hot tier,
    /// counted since the storage's invalidator started. Package tests use this
    /// before warming a row, so a preceding write cannot asynchronously evict that
    /// warm entry. Returns false if caching is disabled, `timeout` passes, the
    /// calling task is cancelled, or the invalidator stops before consuming the
    /// requested number of changes.
    package func waitForCacheInvalidations(
        _ count: Int,
        timeout: Duration = .seconds(10)
    ) async -> Bool {
        guard let cacheInvalidator else { return false }
        return await cacheInvalidator.waitForConsumedChanges(count, timeout: timeout)
    }

    /// Validate and register an existing schema without DDL or any write; see
    /// `Storage.openExisting(schema:)`. Registration follows PostgreSQL's own merge
    /// rule (`PostgreSQLBackend.mergedDeclarations`). All SQL identifiers, then the
    /// kit ID, are validated before backend work. A refusal changes no database
    /// state. Evicts this storage's present-read cache on success or failure, as
    /// `open(schema:)` does: a row cached before the registration was read without
    /// a declaration, and reads now decode by the registered types, so a surviving
    /// entry would answer with the old decoding. Emits no `TableChange`.
    public func openExisting(schema: SchemaDeclaration) async throws {
        let caching = rowStore as? CachingRowStore
        do {
            try schema.validateTableNames()
            try await backend.openExistingSchema(schema)
            await caching?.invalidateAllPresent()
        } catch {
            await caching?.invalidateAllPresent()
            throw error
        }
    }

    /// Whether a base table named `name` resolves on the pool; see
    /// `Storage.tableExists(_:)`. Case-sensitive, and the `_storagekit_` refusal is
    /// exact.
    public func tableExists(_ name: String) async throws -> Bool {
        try await backend.tableExists(name)
    }

    /// Whether every user schema of the database holds no ordinary, partitioned
    /// or foreign table; see `Storage.hasNoTables()`. Independent of search_path.
    /// Issues no DDL of its own; the pool creates `moot` on its first connection.
    public func hasNoTables() async throws -> Bool {
        try await backend.hasNoTables()
    }

    public func close() async {
        cacheInvalidator?.cancel()
        backend.observerRegistry.finish()
        await pool.close()
    }
}
