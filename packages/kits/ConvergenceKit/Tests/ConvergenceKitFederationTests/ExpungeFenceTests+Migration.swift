// ExpungeFenceTests+Migration.swift: expunge fence tests of the v7 to v8 migration.

import Testing
import Foundation
@testable import ConvergenceKitFederation
import ConvergenceKit
import SubstrateTypes
import PersistenceKit
import PersistenceKitInMemory

extension FederationExpungeFenceTests {

    // MARK: Migration

    @Test func expunge_fence_migration_adds_empty_table_preserving_rows() async throws {
        let storage = InMemoryStorage(configuration: EstateConfiguration(estateID: UUID(), backend: .inMemory))
        try await storage.open(schema: fixtureSchema)
        let current = FederationStateActor.fedSyncSchemaDeclaration
        // The v7 shape: the current tables without the fence table.
        let beforeFence = SchemaDeclaration(
            kitID: current.kitID,
            version: 7,
            tables: current.tables.filter { $0.name != fenceTable }
        )
        try await storage.migrate(to: beforeFence)
        let entry = try queuedEntry(key: UUID(), note: "pre-upgrade")
        _ = try await storage.rowStore.insert(table: outboxTable, values: [
            "id": .uuid(entry.id),
            "table_name": .text(entry.tableName),
            "row_key": .text(entry.rowKey),
            "hlc_wire": .blob(entry.hlcWireBytes),
            "payload": .blob(entry.payload),
            "enqueued_at": .text(entry.enqueuedAt),
        ])

        try await FederationStateActor.ensureFedSyncMetaTable(storage: storage)

        #expect(FederationSyncEngine.outboundFenceTable == "_fed_outbound_fence")
        #expect(try await storage.tableExists(fenceTable))
        #expect(try await storage.currentSchemaVersion(for: current.kitID) == 8)
        #expect(try await fencedKeys(storage).isEmpty, "the new table starts empty")
        #expect(try await FedOutboxStore.readBatch(from: storage, table: outboxTable).map(\.payload)
                == [entry.payload], "the queued row survives the migration")
    }
}
