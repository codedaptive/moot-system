// FederationStateActor+FedSyncMetaTable.swift
//
// Creates or upgrades the Federation side tables.

import PersistenceKit

extension FederationStateActor {
    /// Create or upgrade the Federation side tables to
    /// `fedSyncSchemaDeclaration`. `enable()` calls it before any
    /// `applyInbound`; internal so tests that call `applyInbound` directly can
    /// run it in setup.
    static func ensureFedSyncMetaTable(storage: any Storage) async throws {
        // migrate(to:) is additive; it never touches the application schema.
        try await storage.migrate(to: fedSyncSchemaDeclaration)
    }
}
