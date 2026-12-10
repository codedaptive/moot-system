// SnapshotRegistryTests.swift
//
// Tests for snapshot registry + attestations.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitInMemory

struct SnapshotRegistryTests {

    func makeStorage() -> InMemoryStorage {
        InMemoryStorage(configuration: EstateConfiguration(
            estateID: UUID(),
            backend: .inMemory
        ))
    }

    /// Schema including snapshot tables.
    func snapshotSchema() -> SchemaDeclaration {
        SchemaDeclaration(
            kitID: "SnapshotTestKit",
            version: 1,
            tables: [
                SnapshotSchema.registryTable,
                SnapshotSchema.attestationsTable,
            ]
        )
    }

    // MARK: - Snapshot registry CRUD

    @Test func createSnapshotMintsIdAndRecordsHlc() async throws {
        let storage = makeStorage()
        try await storage.open(schema: snapshotSchema())

        let hlc = HLC(physicalTime: 1_000_000, logicalCount: 1, nodeID: 0)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let record = try await SnapshotRegistryOps.createSnapshot(
            rowStore: storage.rowStore,
            hlc: hlc,
            label: "test-snap",
            createdAt: now,
            attestations: []
        )

        #expect(record.hlc == hlc)
        #expect(record.label == "test-snap")
        #expect(record.createdAt == now)
        #expect(!record.snapshotId.rawValue.isEmpty)
    }

    @Test func listSnapshotsOrderedByHlc() async throws {
        let storage = makeStorage()
        try await storage.open(schema: snapshotSchema())

        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let snap1 = try await SnapshotRegistryOps.createSnapshot(
            rowStore: storage.rowStore,
            hlc: HLC(physicalTime: 1_000, logicalCount: 1, nodeID: 0),
            label: "first",
            createdAt: now,
            attestations: []
        )
        let snap2 = try await SnapshotRegistryOps.createSnapshot(
            rowStore: storage.rowStore,
            hlc: HLC(physicalTime: 3_000, logicalCount: 1, nodeID: 0),
            label: "third",
            createdAt: now,
            attestations: []
        )
        let snap3 = try await SnapshotRegistryOps.createSnapshot(
            rowStore: storage.rowStore,
            hlc: HLC(physicalTime: 2_000, logicalCount: 1, nodeID: 0),
            label: "second",
            createdAt: now,
            attestations: []
        )

        let list = try await SnapshotRegistryOps.listSnapshots(rowStore: storage.rowStore)

        #expect(list.count == 3)
        // Ordered by HLC ascending: snap1 (1000), snap3 (2000), snap2 (3000).
        #expect(list[0].snapshotId == snap1.snapshotId)
        #expect(list[1].snapshotId == snap3.snapshotId)
        #expect(list[2].snapshotId == snap2.snapshotId)
    }

    @Test func deleteSnapshotRemovesRegistryRow() async throws {
        let storage = makeStorage()
        try await storage.open(schema: snapshotSchema())

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let snap = try await SnapshotRegistryOps.createSnapshot(
            rowStore: storage.rowStore,
            hlc: HLC(physicalTime: 1_000, logicalCount: 1, nodeID: 0),
            label: nil,
            createdAt: now,
            attestations: []
        )

        let deleted = try await SnapshotRegistryOps.deleteSnapshot(
            rowStore: storage.rowStore,
            snapshotId: snap.snapshotId
        )
        #expect(deleted == true)

        let list = try await SnapshotRegistryOps.listSnapshots(rowStore: storage.rowStore)
        #expect(list.isEmpty)
    }

    @Test func deleteNonexistentSnapshotReturnsFalse() async throws {
        let storage = makeStorage()
        try await storage.open(schema: snapshotSchema())

        let deleted = try await SnapshotRegistryOps.deleteSnapshot(
            rowStore: storage.rowStore,
            snapshotId: SnapshotId("nonexistent")
        )
        #expect(deleted == false)
    }

    @Test func nilLabelRoundTrips() async throws {
        let storage = makeStorage()
        try await storage.open(schema: snapshotSchema())

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        _ = try await SnapshotRegistryOps.createSnapshot(
            rowStore: storage.rowStore,
            hlc: HLC(physicalTime: 1_000, logicalCount: 1, nodeID: 0),
            label: nil,
            createdAt: now,
            attestations: []
        )

        let list = try await SnapshotRegistryOps.listSnapshots(rowStore: storage.rowStore)
        #expect(list.count == 1)
        #expect(list[0].label == nil)
    }
}
