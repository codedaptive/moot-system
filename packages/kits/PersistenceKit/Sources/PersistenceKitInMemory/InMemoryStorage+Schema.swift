// InMemoryStorage+Schema.swift
//
// Schema open, validation, ledger reads and migration on InMemoryStorage.

import Foundation
import PersistenceKit
import SubstrateTypes

extension InMemoryStorage {
    /// Apply `schema`, evicting this storage's present-read cache on success or failure.
    /// Emits no `TableChange`; a first open's cache is empty, so eviction is a no-op.
    public func open(schema: SchemaDeclaration) async throws {
        let caching = rowStore as? CachingRowStore
        do {
            // Validate all SQL identifiers, then the kit ID, before any state
            // changes, as the SQL backends do. The runner refuses a ladder hole
            // before it changes any state, and on a failed hop restores the state from entry (first
            // hop) or from that hop's start (later hop), whether or not the owner
            // catches the error and commits.
            try schema.validateTableNames()
            try await stateActor.openSchema(schema)
            await caching?.invalidateAllPresent()
        } catch {
            await caching?.invalidateAllPresent()
            throw error
        }
    }

    /// Validate that the tables `schema` declares are already held with the declared
    /// column types, at the stored ledger version; see `Storage.openExisting(schema:)`.
    ///
    /// InMemory keeps each table's declaration in its state, and that declaration is
    /// what typed reads decode by, so there is nothing further to register: this is
    /// validation only. It creates no table, changes no ledger version and records no
    /// undo. InMemory has no per-table owner, so there is no cross-kit refusal.
    public func openExisting(schema: SchemaDeclaration) async throws {
        try schema.validateTableNames()
        try await stateActor.validateExistingSchema(schema)
    }

    /// Whether the exact table name `name` is held; see `Storage.tableExists(_:)`.
    /// Case is significant and the `_storagekit_` refusal is exact: the backend keeps
    /// no internal `_storagekit_*` tables, so the refusal only keeps the question
    /// the same on every backend.
    public func tableExists(_ name: String) async throws -> Bool {
        try validateSQLIdentifier(name)
        if name.hasPrefix(InMemoryStateActor.reservedTablePrefix) {
            throw StorageError.invalidQuery(detail: "reserved table name: \(name)")
        }
        return await stateActor.hasTable(name)
    }

    /// Whether no ledger, ordinary/dataset table or materialized blob/audit table
    /// is held; see `Storage.hasNoTables()`. Reads state without write admission.
    public func hasNoTables() async throws -> Bool {
        await stateActor.hasNoTables()
    }

    public func currentSchemaVersion() async throws -> Int {
        await stateActor.schemaVersion()
    }

    public func currentSchemaVersion(for kitID: String) async throws -> Int {
        await stateActor.schemaVersion(for: kitID)
    }

    /// What the ledger records for `kitID`; see `Storage.schemaLedgerVersion(for:)`.
    /// InMemory holds no ledger table: its ledger exists once an `open` or `migrate`
    /// on this instance has passed SQL-identifier and kit-ID validation, and from then
    /// on unless an enclosing transaction rolls back, which restores the whole state
    /// and with it the absence. A never-opened instance, or one whose only open was
    /// refused at that validation, reads `.absent`. A refusal after validation (a ladder
    /// hole, a failed hop) leaves the ledger present, as the SQL backends' ledger DDL
    /// does. `openExisting` does not create the ledger.
    public func schemaLedgerVersion(for kitID: String) async throws -> SchemaLedgerVersion {
        await stateActor.schemaLedgerVersion(for: kitID)
    }

    /// Move the kit's ledger row; see `Storage.renameSchemaKit(from:to:)`.
    /// Validates both IDs before entering the actor's write-admission queue.
    public func renameSchemaKit(from oldKitID: String, to newKitID: String) async throws -> SchemaKitRenameOutcome {
        try validateKitID(oldKitID)
        try validateKitID(newKitID)
        return await stateActor.renameSchemaKit(from: oldKitID, to: newKitID)
    }

    /// Run migrations, evicting this storage's present-read cache on success or failure.
    /// Evicts even if an earlier hop committed before failure; emits no `TableChange`.
    public func migrate(to schema: SchemaDeclaration) async throws {
        let caching = rowStore as? CachingRowStore
        do {
            try schema.validateTableNames()
            try await stateActor.applyMigrations(schema)
            await caching?.invalidateAllPresent()
        } catch {
            await caching?.invalidateAllPresent()
            throw error
        }
    }
}
