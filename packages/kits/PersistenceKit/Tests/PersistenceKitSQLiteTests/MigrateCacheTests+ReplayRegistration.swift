// MigrateCacheTests+ReplayRegistration.swift
// MigrateCacheTests: replayLadder refreshes the inventory snapshot shape and typed declarations.

import Testing
import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport

extension MigrateCacheTests {

    /// Rust twin: `replay_ladder_drop_column_refreshes_inventory_snapshot_shape_sqlite`.
    /// The inventory snapshot sizes each row from the registered declaration's columns,
    /// so the registration must already describe the replayed table. The replay leaves the
    /// ledger untouched, and the snapshot must show the surviving shape after the DROP COLUMN.
    @Test("replayLadder after DROP COLUMN refreshes the inventory snapshot shape")
    func replayLadderDropColumnRefreshesInventorySnapshotShape() async throws {
        let dir = try PersistenceScratchDirectory.directory("replay-ladder-drop-column-inventory-shape")
        let estate = try SQLiteStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .sqlite(url: dir.appendingPathComponent("estate.sqlite"), busyTimeout: 5),
            cacheConfig: .disabled
        ))
        try await estate.open(schema: Self.inventoryV1)
        for table in ["drawers", "nodes"] {
            _ = try await estate.rowStore.insert(table: table, values: [
                "id": .uuid(UUID()), "name": .text(table), "legacy": .text("x"),
            ])
        }
        let before = try await estate.captureInventorySnapshot()
        #expect(Set(try #require(before.drawers.first).values.keys) == Set(["id", "name", "legacy"]))
        #expect(Set(try #require(before.nodes.first).values.keys) == Set(["id", "name", "legacy"]))

        try await estate.replayLadder(schema: Self.inventoryV2, fromVersion: 1)

        let after = try await estate.captureInventorySnapshot()
        #expect(Set(try #require(after.drawers.first).values.keys) == Set(["id", "name"]),
                "the replayed hop dropped legacy from drawers, so the snapshot must not carry it")
        #expect(Set(try #require(after.nodes.first).values.keys) == Set(["id", "name"]),
                "the replayed hop dropped legacy from nodes, so the snapshot must not carry it")
        await estate.close()
    }

    /// Rust twin: `replay_ladder_add_column_refreshes_typed_table_declaration_sqlite`.
    /// `payload_id` is added by a replay from version 1, and it must decode as a uuid on
    /// typed reads and in the inventory snapshot. The snapshot reads `drawers` and `nodes`
    /// and fails for a table with no registration, so both are declared here.
    @Test("replayLadder after ADD COLUMN refreshes the typed table declaration")
    func replayLadderAddColumnRefreshesTypedTableDeclaration() async throws {
        let dir = try PersistenceScratchDirectory.directory("replay-ladder-add-column-typed-declaration")
        let estate = try SQLiteStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .sqlite(url: dir.appendingPathComponent("estate.sqlite"), busyTimeout: 5),
            cacheConfig: .disabled
        ))
        let payloadColumn = ColumnDeclaration.uuid("payload_id", nullable: true)
        let v1 = SchemaDeclaration(
            kitID: "TypedMigrationKit",
            version: 1,
            tables: ["typed_rows", "drawers", "nodes"].map {
                TableDeclaration(name: $0, columns: [.uuid("id")], primaryKey: ["id"])
            }
        )
        let v2 = SchemaDeclaration(
            kitID: "TypedMigrationKit",
            version: 2,
            tables: [
                TableDeclaration(name: "typed_rows", columns: [.uuid("id"), payloadColumn], primaryKey: ["id"]),
                TableDeclaration(name: "drawers", columns: [.uuid("id"), payloadColumn], primaryKey: ["id"]),
                TableDeclaration(name: "nodes", columns: [.uuid("id")], primaryKey: ["id"]),
            ],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                .addColumn(table: "typed_rows", column: payloadColumn),
                .addColumn(table: "drawers", column: payloadColumn),
            ])]
        )

        try await estate.open(schema: v1)
        try await estate.replayLadder(schema: v2, fromVersion: 1)
        let rowID = UUID()
        let payloadID = UUID()
        _ = try await estate.rowStore.insert(
            table: "typed_rows",
            values: ["id": .uuid(rowID), "payload_id": .uuid(payloadID)]
        )
        _ = try await estate.rowStore.insert(
            table: "drawers",
            values: ["id": .uuid(rowID), "payload_id": .uuid(payloadID)]
        )

        let rows = try await estate.rowStore.query(table: "typed_rows", where: nil)
        #expect(rows.count == 1)
        #expect(rows[0]["payload_id"] == .uuid(payloadID),
                "the replayed ADD COLUMN must decode payload_id as a uuid on typed reads")

        let snapshot = try await estate.captureInventorySnapshot()
        let drawer = try #require(snapshot.drawers.first)
        #expect(Set(drawer.values.keys) == Set(["id", "payload_id"]),
                "the inventory snapshot must include the replayed payload_id column")
        #expect(drawer["payload_id"] == .uuid(payloadID),
                "the inventory snapshot must decode payload_id as a uuid")
        await estate.close()
    }
}
