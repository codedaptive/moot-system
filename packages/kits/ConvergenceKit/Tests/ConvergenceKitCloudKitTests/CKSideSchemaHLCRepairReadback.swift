// CKSideSchemaHLCRepairReadback.swift
//
// Read-back and input helpers for the CKSideSchema HLC repair tests: expected and
// stored wires, row snapshots, counts, the manifest and inbound upserts and tombstones.

import Testing
import Foundation
import CloudKit
import SubstrateTypes
import PersistenceKit
import PersistenceKitInMemory
import ConvergenceKit
@testable import ConvergenceKitCloudKit
@testable import ConvergenceKitCloudKitTestSupport

/// The five NULL-wire rows the legacy estate seeds, each with its hand-derived wire.
func repairExpectedNullRows() -> [(table: String, primaryKey: UUID, wire: [UInt8])] {
    [
        (table: "items", primaryKey: repairLiveZeroID, wire: RepairVector.wireZero),
        (table: "items", primaryKey: repairLiveFifteenID, wire: RepairVector.wireNodeFifteen),
        (table: "items", primaryKey: repairTombZeroID, wire: RepairVector.wireZero),
        (table: "items", primaryKey: repairTombThreeID, wire: RepairVector.wireNodeThree),
        (table: "notes", primaryKey: repairLiveFifteenID, wire: RepairVector.wireNodeThree),
    ]
}

/// The expected wire for a `_ck_sync_meta` row, matched on (table_name, primary_key), or nil
/// when the row is not one of the NULL-wire rows.
func repairExpectedWire(for row: [String: TypedValue]) -> [UInt8]? {
    guard case .text(let table) = row["table_name"] ?? .null,
          case .text(let key) = row["primary_key"] ?? .null else { return nil }
    return repairExpectedNullRows()
        .first { $0.table == table && $0.primaryKey.uuidString == key }?.wire
}

/// The `sync_hlc_wire` bytes of the `_ck_sync_meta` row for (table, primaryKey). Nil when the
/// cell is NULL or the row is missing.
func repairStoredWire(
    _ storage: any Storage, table: String, primaryKey: UUID
) async throws -> [UInt8]? {
    let rows = try await storage.rowStore.query(
        table: "_ck_sync_meta",
        where: .and([
            .eq(Column(table: "_ck_sync_meta", name: "table_name"), .text(table)),
            .eq(Column(table: "_ck_sync_meta", name: "primary_key"), .text(primaryKey.uuidString)),
        ])
    )
    guard rows.count == 1, case .blob(let wire) = rows[0]["sync_hlc_wire"] ?? .null else {
        return nil
    }
    return [UInt8](wire)
}

/// The rows of `table`, each read over `columns`. A NULL cell and an absent cell both read as
/// `.null`, so a column a migration adds compares equal to one that was never written.
func repairRows(
    _ storage: any Storage, table: String, columns: [String]
) async throws -> [[String: TypedValue]] {
    let stored = try await storage.rowStore.query(table: table)
    let cells = stored.map { row -> [String: TypedValue] in
        var normalised: [String: TypedValue] = [:]
        for column in columns {
            normalised[column] = row[column] ?? .null
        }
        return normalised
    }
    return repairSortRows(cells)
}

/// Sort rows on their rendered text, so two snapshots compare as sets.
func repairSortRows(_ rows: [[String: TypedValue]]) -> [[String: TypedValue]] {
    rows.sorted { repairRendered($0) < repairRendered($1) }
}

private func repairRendered(_ row: [String: TypedValue]) -> String {
    row.keys.sorted().map { "\($0)=\(row[$0] ?? .null)" }.joined(separator: ";")
}

/// Every table the repair must leave intact, read in full, keyed by table name.
func repairEstateSnapshot(_ storage: any Storage) async throws -> [String: [[String: TypedValue]]] {
    var snapshot: [String: [[String: TypedValue]]] = [:]
    snapshot["_ck_sync_meta"] = try await repairRows(storage, table: "_ck_sync_meta",
                                                     columns: repairMetaColumns)
    snapshot["_ck_sync_meta_cols"] = try await repairRows(storage, table: "_ck_sync_meta_cols",
                                                          columns: repairMetaColsColumns)
    snapshot["_ck_change_token"] = try await repairRows(storage, table: "_ck_change_token",
                                                        columns: repairTokenColumns)
    snapshot["items"] = try await repairRows(storage, table: "items", columns: repairItemColumns)
    snapshot["notes"] = try await repairRows(storage, table: "notes", columns: repairNoteColumns)
    return snapshot
}

func repairNullWireCount(_ meta: [[String: TypedValue]]) -> Int {
    meta.filter { ($0["sync_hlc_wire"] ?? .null) == .null }.count
}

func repairItemRows(_ storage: any Storage, id: UUID) async throws -> [StorageRow] {
    try await storage.rowStore.query(
        table: "items",
        where: .eq(Column(table: "items", name: "id"), .uuid(id))
    )
}

func repairItemsTable() -> SyncedTable {
    SyncedTable(name: "items", primaryKeyColumn: "id", conflictPolicy: .lastWriterWinsByHLC)
}

func repairManifest() -> SyncManifest {
    SyncManifest(
        kitID: "TestKit",
        schemaVersion: 1,
        zoneIdentifier: "CVK-HLC-REPAIR",
        tables: [repairItemsTable()]
    )
}

/// An inbound upsert for `items`, stamped with an HLC at `hlcTime` on node 1.
func repairUpsert(id: UUID, note: String, hlcTime: Int64) -> DecodedRecord {
    DecodedRecord(
        table: "items",
        rowKey: id,
        values: ["id": .uuid(id), "flags": .bitmap(0), "note": .text(note)],
        syncMeta: SyncMeta(hlc: HLC(physicalTime: hlcTime, logicalCount: 0, nodeID: 1),
                           schemaVersion: 1, kitID: "TestKit")
    )
}

/// An inbound tombstone for `items`, stamped with an HLC at `hlcTime` on node 1.
func repairTombstone(id: UUID, hlcTime: Int64) -> DecodedRecord {
    var decoded = DecodedRecord(
        table: "items",
        rowKey: id,
        values: [:],
        syncMeta: SyncMeta(hlc: HLC(physicalTime: hlcTime, logicalCount: 0, nodeID: 1),
                           schemaVersion: 1, kitID: "TestKit")
    )
    decoded.isTombstone = true
    return decoded
}
