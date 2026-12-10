// CKSideSchemaHLCRepairEstate.swift
//
// The legacy estate the CKSideSchema HLC repair tests start from: row IDs, column
// lists, storage, the pre-v10 side schema and the seeding helpers. Read-back helpers
// are in CKSideSchemaHLCRepairReadback.swift. Over 150 lines: it is one fixture (the
// v9 side schema declaration alone is 46 lines), kept whole.

import Testing
import Foundation
import CloudKit
import SubstrateTypes
import PersistenceKit
import PersistenceKitInMemory
import ConvergenceKit
@testable import ConvergenceKitCloudKit
@testable import ConvergenceKitCloudKitTestSupport

let repairLiveZeroID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
let repairLiveFifteenID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!
let repairTombZeroID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A3")!
let repairTombThreeID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A4")!
let repairValidID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A5")!

let repairMetaColumns = [
    "table_name", "primary_key", "sync_hlc", "schema_version", "is_deleted", "kit_id", "sync_hlc_wire",
]
let repairMetaColsColumns = ["table_name", "primary_key", "column_name", "col_hlc", "col_hlc_wire"]
let repairTokenColumns = ["zone_name", "token", "updated_at"]
let repairItemColumns = ["id", "note", "flags"]
let repairNoteColumns = ["id", "body"]

/// The application schema: `items` (the synced table) and `notes` (a second table, for the
/// composite-key test).
func repairOpenStorage() async throws -> any Storage {
    let storage = InMemoryStorage(configuration: EstateConfiguration(
        estateID: UUID(),
        backend: .inMemory
    ))
    try await storage.open(schema: SchemaDeclaration(
        kitID: "TestKit",
        version: 1,
        tables: [
            TableDeclaration(
                name: "items",
                columns: [.uuid("id"), .text("note"), .bitmap("flags")],
                primaryKey: ["id"]
            ),
            TableDeclaration(
                name: "notes",
                columns: [.uuid("id"), .text("body")],
                primaryKey: ["id"]
            ),
        ],
        indices: [],
        migrations: []
    ))
    return storage
}

/// The pre-v10 side tables. `_ck_sync_meta` has the legacy `sync_hlc` packed column and no
/// `sync_hlc_wire`; `_ck_sync_meta_cols` has `col_hlc` and no `col_hlc_wire`. The v9 → v10 step
/// adds the wire columns and leaves existing rows NULL in them. `_ck_change_token` is the same
/// in v9 and v10.
private func repairLegacyV9SideSchema() -> SchemaDeclaration {
    SchemaDeclaration(
        kitID: "ConvergenceKit",
        version: 9,
        tables: [
            TableDeclaration(
                name: "_ck_sync_meta",
                columns: [
                    ColumnDeclaration(name: "table_name", type: .text, nullable: false),
                    ColumnDeclaration(name: "primary_key", type: .text, nullable: false),
                    ColumnDeclaration(name: "sync_hlc", type: .int, nullable: false,
                                      defaultValue: .int(0)),
                    ColumnDeclaration(name: "schema_version", type: .int, nullable: false,
                                      defaultValue: .int(0)),
                    ColumnDeclaration(name: "is_deleted", type: .int, nullable: false,
                                      defaultValue: .int(0)),
                    ColumnDeclaration(name: "kit_id", type: .text, nullable: false,
                                      defaultValue: .text("")),
                ],
                primaryKey: ["table_name", "primary_key"]
            ),
            TableDeclaration(
                name: "_ck_sync_meta_cols",
                columns: [
                    ColumnDeclaration(name: "table_name", type: .text, nullable: false),
                    ColumnDeclaration(name: "primary_key", type: .text, nullable: false),
                    ColumnDeclaration(name: "column_name", type: .text, nullable: false),
                    ColumnDeclaration(name: "col_hlc", type: .int, nullable: false,
                                      defaultValue: .int(0)),
                ],
                primaryKey: ["table_name", "primary_key", "column_name"]
            ),
            TableDeclaration(
                name: "_ck_change_token",
                columns: [
                    ColumnDeclaration(name: "zone_name", type: .text, nullable: false),
                    ColumnDeclaration(name: "token", type: .blob, nullable: false),
                    ColumnDeclaration(name: "updated_at", type: .text, nullable: false),
                ],
                primaryKey: ["zone_name"]
            ),
        ],
        indices: [],
        migrations: []
    )
}

/// Seed one pre-upgrade `_ck_sync_meta` row: the legacy packed value only, with no `sync_hlc_wire`.
private func repairSeedLegacyMeta(
    _ storage: any Storage, table: String, primaryKey: UUID, packed: Int64, deleted: Int64
) async throws {
    _ = try await storage.rowStore.upsertSync(
        table: "_ck_sync_meta",
        values: [
            "table_name": .text(table),
            "primary_key": .text(primaryKey.uuidString),
            "sync_hlc": .int(packed),
            "schema_version": .int(1),
            "is_deleted": .int(deleted),
            "kit_id": .text("TestKit"),
        ],
        conflictColumns: ["table_name", "primary_key"]
    )
}

/// Seed one `_ck_sync_meta` row after the upgrade, written with `sync_hlc_wire` populated. The
/// `packed` value is the legacy column. It is passed in so a test can make it disagree with the wire.
func repairSeedCurrentMeta(
    _ storage: any Storage, table: String, primaryKey: UUID, packed: Int64, wire: [UInt8], deleted: Int64
) async throws {
    _ = try await storage.rowStore.upsertSync(
        table: "_ck_sync_meta",
        values: [
            "table_name": .text(table),
            "primary_key": .text(primaryKey.uuidString),
            "sync_hlc": .int(packed),
            "sync_hlc_wire": .blob(Data(wire)),
            "schema_version": .int(1),
            "is_deleted": .int(deleted),
            "kit_id": .text("TestKit"),
        ],
        conflictColumns: ["table_name", "primary_key"]
    )
}

/// Build the pre-upgrade estate. It has NULL-wire rows in `_ck_sync_meta`: live and tombstone,
/// each with the zero and the band-1 packed value. It also has a `notes` row that shares a UUID
/// with an `items` row, plus rows in the other side tables. This function runs no upgrade. Each
/// test runs ensure or enable itself.
func repairLegacyEstate() async throws -> any Storage {
    let storage = try await repairOpenStorage()
    try await storage.migrate(to: repairLegacyV9SideSchema())
    try await repairSeedLegacyMeta(storage, table: "items", primaryKey: repairLiveZeroID,
                                   packed: 0, deleted: 0)
    try await repairSeedLegacyMeta(storage, table: "items", primaryKey: repairLiveFifteenID,
                                   packed: RepairVector.packedNodeFifteen, deleted: 0)
    try await repairSeedLegacyMeta(storage, table: "items", primaryKey: repairTombZeroID,
                                   packed: 0, deleted: 1)
    try await repairSeedLegacyMeta(storage, table: "items", primaryKey: repairTombThreeID,
                                   packed: RepairVector.packedNodeThree, deleted: 1)
    try await repairSeedLegacyMeta(storage, table: "notes", primaryKey: repairLiveFifteenID,
                                   packed: RepairVector.packedNodeThree, deleted: 0)
    _ = try await storage.rowStore.insertSync(table: "items", values: [
        "id": .uuid(repairLiveFifteenID),
        "note": .text("legacy-live"),
        "flags": .bitmap(0),
    ])
    _ = try await storage.rowStore.insertSync(table: "notes", values: [
        "id": .uuid(repairLiveFifteenID),
        "body": .text("legacy-note"),
    ])
    _ = try await storage.rowStore.upsertSync(
        table: "_ck_sync_meta_cols",
        values: [
            "table_name": .text("items"),
            "primary_key": .text(repairLiveFifteenID.uuidString),
            "column_name": .text("note"),
            "col_hlc": .int(0),
        ],
        conflictColumns: ["table_name", "primary_key", "column_name"]
    )
    // A token row for a zone other than the manifest's `CVK-HLC-REPAIR`. enable() loads only the
    // token of manifest.zoneIdentifier, so this row is never decoded. The bytes are not an archived
    // CKServerChangeToken, so the zone must differ from the manifest's or enable would fail on decode.
    // The row stays in the snapshot as unrelated side-table content the repair must preserve.
    _ = try await storage.rowStore.upsertSync(
        table: "_ck_change_token",
        values: [
            "zone_name": .text("CVK-UNRELATED-ZONE"),
            "token": .blob(Data([1, 2, 3])),
            "updated_at": .text("2026-10-25T00:00:00Z"),
        ],
        conflictColumns: ["zone_name"]
    )
    return storage
}
