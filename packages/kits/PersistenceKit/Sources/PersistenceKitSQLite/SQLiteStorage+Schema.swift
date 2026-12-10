// SQLiteStorage+Schema.swift
//
// SQLiteStorage's schema entry points: open, migrate, rename, ladder replay.

import Foundation
import SQLCipher
import PersistenceKit
import EstateEncryption
import SubstrateTypes

extension SQLiteStorage {
    // Schema DDL (open, migrate, renameSchemaKit, replayLadder) is a write
    // and goes through the same foreign-write gate as row writes: another
    // task's open transaction holds it until it ends.
    // openExisting only reads the file and registers declarations in memory.
    //
    // Every registration entry below (open, openExisting, migrate, replayLadder)
    // validates all SQL identifiers first, then the kit ID: before the write
    // gate, before any ledger, meta or audit table is created, and before
    // openExisting's PRAGMA table_xinfo runs. A refused declaration leaves the
    // file exactly as it was.

    /// Apply `schema`, evicting this storage's present-read cache on success or failure.
    /// Emits no `TableChange`; a first open's cache is empty, so eviction is a no-op.
    public func open(schema: SchemaDeclaration) async throws {
        let caching = rowStore as? CachingRowStore
        do {
            try schema.validateTableNames()
            try await backend.gatedWrite { backend in try backend.openSchema(schema) }
            await caching?.invalidateAllPresent()
        } catch {
            await caching?.invalidateAllPresent()
            throw error
        }
    }

    /// Validate and register an existing schema without DDL or any write; see
    /// `Storage.openExisting(schema:)`. Evicts this storage's present-read cache on
    /// success or failure, as `open(schema:)` does: a row cached before the
    /// registration was decoded without a declaration, and reads now decode by the
    /// registered types, so a surviving entry would answer with the old decoding.
    /// Emits no `TableChange`.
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

    /// Whether `main` holds a base table named `name`; see `Storage.tableExists(_:)`.
    /// The reserved-prefix check is ASCII case-insensitive here because the
    /// lookup is.
    public func tableExists(_ name: String) async throws -> Bool {
        try await backend.tableExists(name)
    }

    /// Whether `main` holds no table, including internal and SQLite-generated
    /// tables; see `Storage.hasNoTables()`. Reads no temp or attached catalog.
    public func hasNoTables() async throws -> Bool {
        try await backend.hasNoTables()
    }

    public func close() async {
        cacheInvalidator?.cancel()
        await backend.close()
    }

    public func currentSchemaVersion() async throws -> Int {
        try await backend.currentSchemaVersion()
    }

    public func currentSchemaVersion(for kitID: String) async throws -> Int {
        try await backend.currentSchemaVersion(kitID: kitID)
    }

    /// What `_storagekit_migrations` records for `kitID`; see
    /// `Storage.schemaLedgerVersion(for:)`. `.absent` when `main` holds no such
    /// table; a stored version that is not an INTEGER throws `backendError`, and
    /// an INTEGER reads back as the 64-bit value stored.
    public func schemaLedgerVersion(for kitID: String) async throws -> SchemaLedgerVersion {
        try await backend.schemaLedgerVersion(for: kitID)
    }

    /// Move the kit's ledger row; see `Storage.renameSchemaKit(from:to:)`.
    /// Validates both IDs before waiting for write admission.
    public func renameSchemaKit(from oldKitID: String, to newKitID: String) async throws -> SchemaKitRenameOutcome {
        try validateKitID(oldKitID)
        try validateKitID(newKitID)
        return try await backend.gatedWrite { backend in try backend.renameSchemaKit(from: oldKitID, to: newKitID) }
    }

    /// Run migrations, evicting this storage's present-read cache on success or failure.
    /// Evicts even if an earlier hop committed before failure; emits no `TableChange`.
    public func migrate(to schema: SchemaDeclaration) async throws {
        let caching = rowStore as? CachingRowStore
        do {
            try schema.validateTableNames()
            try await backend.gatedWrite { backend in try backend.applyMigrations(schema) }
            await caching?.invalidateAllPresent()
        } catch {
            await caching?.invalidateAllPresent()
            throw error
        }
    }

    /// The columns `schema`'s ladder adds from `fromVersion` up that this
    /// file lacks. Empty when the objects behind the ledger row all exist.
    public func missingLadderColumns(schema: SchemaDeclaration, fromVersion: Int) async throws -> [LadderColumn] {
        try await backend.missingLadderColumns(schema: schema, fromVersion: fromVersion)
    }

    /// Replay `schema`'s hops from `fromVersion` up, ledger untouched: the
    /// repair for an estate whose ledger row outran its objects.
    /// Evicts this storage's present-read cache after success or failure,
    /// without emitting a `TableChange`.
    public func replayLadder(schema: SchemaDeclaration, fromVersion: Int) async throws {
        let caching = rowStore as? CachingRowStore
        do {
            try schema.validateTableNames()
            try await backend.gatedWrite { backend in try backend.replayLadder(schema: schema, fromVersion: fromVersion) }
            await caching?.invalidateAllPresent()
        } catch {
            await caching?.invalidateAllPresent()
            throw error
        }
    }
}
