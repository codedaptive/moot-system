// PostgreSQLStorage+SchemaVersion.swift
//
// PostgreSQLStorage schema versions, kit rename and migrate.

import Foundation
import SubstrateTypes
import PersistenceKit
@preconcurrency import PostgresNIO
import Logging

extension PostgreSQLStorage {

    public func currentSchemaVersion() async throws -> Int {
        try await backend.currentSchemaVersion()
    }

    public func currentSchemaVersion(for kitID: String) async throws -> Int {
        try await backend.currentSchemaVersion(for: kitID)
    }

    /// What `_storagekit_meta` records for `kitID`; see
    /// `Storage.schemaLedgerVersion(for:)`. `.absent` when no base or partitioned
    /// table of that name resolves; a non-integer value throws
    /// `corruptStoredValue`, a closed pool `backendUnavailable`.
    public func schemaLedgerVersion(for kitID: String) async throws -> SchemaLedgerVersion {
        try await backend.schemaLedgerVersion(for: kitID)
    }

    /// Move the kit's ledger row; see `Storage.renameSchemaKit(from:to:)`.
    /// Validates both IDs before the backend checks out a connection.
    public func renameSchemaKit(from oldKitID: String, to newKitID: String) async throws -> SchemaKitRenameOutcome {
        try validateKitID(oldKitID)
        try validateKitID(newKitID)
        return try await backend.renameSchemaKit(from: oldKitID, to: newKitID)
    }

    /// Run migrations, evicting this storage's present-read cache on success or failure.
    /// Evicts even if an earlier hop committed before failure; emits no `TableChange`.
    public func migrate(to schema: SchemaDeclaration) async throws {
        let caching = rowStore as? CachingRowStore
        do {
            try schema.validateTableNames()
            try await backend.applyMigrations(schema)
            await caching?.invalidateAllPresent()
        } catch {
            await caching?.invalidateAllPresent()
            throw error
        }
    }
}
