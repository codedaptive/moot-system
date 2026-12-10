// CKSideSchemaHLCRepairTests.swift
//
// Tests for the CKSideSchema sync_hlc_wire repair: ensure and enable leave legacy
// NULL rows alone; the explicit repair fills them with hand-derived wires and fences
// stale writes. Fixtures: RepairVector.swift, CKSideSchemaHLCRepairEstate.swift and
// CKSideSchemaHLCRepairReadback.swift.

import Testing
import Foundation
import CloudKit
import SubstrateTypes
import PersistenceKit
import PersistenceKitInMemory
import ConvergenceKit
@testable import ConvergenceKitCloudKit
@testable import ConvergenceKitCloudKitTestSupport

@Suite("CKSideSchema HLC repair")
struct CKSideSchemaHLCRepairTests {

    @Test("ensure leaves legacy NULL sync_hlc_wire rows unchanged")
    func ensureLeavesLegacyNullRowsUnchanged() async throws {
        let storage = try await repairLegacyEstate()
        let before = try await repairRows(storage, table: "_ck_sync_meta", columns: repairMetaColumns)
        #expect(repairNullWireCount(before) == 5, "the fixture seeds five legacy rows with no wire")

        try await CKSideSchema.ensure(storage: storage)

        let after = try await repairRows(storage, table: "_ck_sync_meta", columns: repairMetaColumns)
        #expect(after == before, "ensure is schema-only: it must not write sync_hlc_wire on legacy rows")
        #expect(repairNullWireCount(after) == 5, "every legacy row keeps a NULL sync_hlc_wire after ensure")
    }

    @Test("public enable leaves legacy NULL sync_hlc_wire rows unchanged")
    func publicEnableLeavesLegacyNullRowsUnchanged() async throws {
        let storage = try await repairLegacyEstate()
        let before = try await repairRows(storage, table: "_ck_sync_meta", columns: repairMetaColumns)
        #expect(repairNullWireCount(before) == 5, "the fixture seeds five legacy rows with no wire")

        let engine = CloudKitSyncEngine(containerIdentifier: nil)
        await engine.stateActor.setTestDatabase(CloudZoneFake())
        try await engine.enable(manifest: repairManifest(), storage: storage)
        try await engine.disable()

        let after = try await repairRows(storage, table: "_ck_sync_meta", columns: repairMetaColumns)
        #expect(after == before, "the shipped enable path must not run the explicit repair, directly or through ensure")
        #expect(repairNullWireCount(after) == 5, "every legacy row keeps a NULL sync_hlc_wire after enable")
    }

    @Test("explicit repair fills each NULL row with its hand-derived wire, keyed by table and primary key")
    func explicitRepairReconstructsNullRows() async throws {
        let storage = try await repairLegacyEstate()
        try await CKSideSchema.ensure(storage: storage)
        try await repairSeedCurrentMeta(storage, table: "items", primaryKey: repairValidID,
                                        packed: RepairVector.packedNodeThree,
                                        wire: RepairVector.wireExisting, deleted: 0)

        // Precondition: the upgrade leaves the legacy rows NULL. This is non-fatal so the
        // vector checks below still run and report.
        for expected in repairExpectedNullRows() {
            let wire = try await repairStoredWire(storage, table: expected.table,
                                                  primaryKey: expected.primaryKey)
            #expect(wire == nil,
                    "ensure must leave \(expected.table)|\(expected.primaryKey) NULL until the explicit repair runs")
        }

        try await CKSideSchema.backfillSyncHLCWireIfNeeded(storage: storage)

        for expected in repairExpectedNullRows() {
            let wire = try await repairStoredWire(storage, table: expected.table,
                                                  primaryKey: expected.primaryKey)
            #expect(wire == expected.wire,
                    "\(expected.table)|\(expected.primaryKey) must reconstruct to its hand-derived wire")
        }

        let valid = try await repairStoredWire(storage, table: "items", primaryKey: repairValidID)
        #expect(valid == RepairVector.wireExisting,
                "a row with a valid wire keeps it, even when its packed value reconstructs to something else")
    }

    @Test("explicit repair changes only NULL sync_hlc_wire cells")
    func explicitRepairChangesOnlyNullWireCells() async throws {
        let storage = try await repairLegacyEstate()
        try await CKSideSchema.ensure(storage: storage)
        try await repairSeedCurrentMeta(storage, table: "items", primaryKey: repairValidID,
                                        packed: RepairVector.packedNodeThree,
                                        wire: RepairVector.wireExisting, deleted: 0)
        let before = try await repairEstateSnapshot(storage)
        #expect(repairNullWireCount(before["_ck_sync_meta"] ?? []) == 5,
                "precondition: the five legacy rows are NULL before the explicit repair")

        try await CKSideSchema.backfillSyncHLCWireIfNeeded(storage: storage)

        let after = try await repairEstateSnapshot(storage)
        // Expected: every table as it was, except that each NULL wire cell now holds its
        // hand-derived wire. The existing valid wire, the legacy columns, the application rows,
        // the other side tables and the row counts are all unchanged.
        let filledMeta = (before["_ck_sync_meta"] ?? []).map { row -> [String: TypedValue] in
            var filled = row
            if (row["sync_hlc_wire"] ?? .null) == .null, let wire = repairExpectedWire(for: row) {
                filled["sync_hlc_wire"] = .blob(Data(wire))
            }
            return filled
        }
        var expected = before
        expected["_ck_sync_meta"] = repairSortRows(filledMeta)
        #expect(after == expected, "the repair may write only the NULL sync_hlc_wire cells")
    }

    @Test("repeated explicit repair is snapshot-identical")
    func repeatedExplicitRepairIsSnapshotIdentical() async throws {
        let storage = try await repairLegacyEstate()
        try await CKSideSchema.ensure(storage: storage)
        let beforeMeta = try await repairRows(storage, table: "_ck_sync_meta", columns: repairMetaColumns)
        #expect(repairNullWireCount(beforeMeta) == 5, "precondition: the five legacy rows are NULL")

        try await CKSideSchema.backfillSyncHLCWireIfNeeded(storage: storage)
        let first = try await repairEstateSnapshot(storage)

        try await CKSideSchema.backfillSyncHLCWireIfNeeded(storage: storage)
        let second = try await repairEstateSnapshot(storage)

        #expect(second == first, "a second repair finds no NULL rows and writes nothing")
        #expect(repairNullWireCount(first["_ck_sync_meta"] ?? []) == 0,
                "after one repair no _ck_sync_meta row has a NULL sync_hlc_wire")
    }

    @Test("explicit repair on a fresh current schema is a no-op")
    func explicitRepairOnFreshSchemaIsNoOp() async throws {
        let storage = try await repairOpenStorage()
        try await CKSideSchema.ensure(storage: storage)
        // Current writers stamp the wire and leave the legacy column at its default of 0. The
        // live row's wire is valid, so the repair must not touch it.
        try await repairSeedCurrentMeta(storage, table: "items", primaryKey: repairValidID,
                                        packed: 0, wire: RepairVector.wireExisting, deleted: 0)
        try await repairSeedCurrentMeta(storage, table: "items", primaryKey: repairTombZeroID,
                                        packed: 0, wire: RepairVector.wireNodeFifteen, deleted: 1)
        let before = try await repairEstateSnapshot(storage)
        #expect(before["_ck_sync_meta"]?.count == 2, "the fresh schema holds the two rows seeded above")

        try await CKSideSchema.backfillSyncHLCWireIfNeeded(storage: storage)

        let after = try await repairEstateSnapshot(storage)
        #expect(after == before, "the repair on a current-schema estate changes nothing")
    }

    @Test("repaired live row fences a stale upsert and a stale delete in a fresh actor")
    func repairedLiveRowFencesStaleWrites() async throws {
        let storage = try await repairLegacyEstate()
        try await CKSideSchema.ensure(storage: storage)
        try await CKSideSchema.backfillSyncHLCWireIfNeeded(storage: storage)

        // A fresh actor has no cache. Each decision below reads the repaired wire from storage.
        let fresh = CloudKitStateActor(containerIdentifier: nil)

        try await fresh.applyInbound(
            repairUpsert(id: repairLiveFifteenID, note: "stale-upsert", hlcTime: 1_000),
            syncedTable: repairItemsTable(), storage: storage)
        var rows = try await repairItemRows(storage, id: repairLiveFifteenID)
        #expect(rows.count == 1 && rows.first?["note"] == .text("legacy-live"),
                "a stale upsert below the repaired HLC must be rejected")

        try await fresh.applyInbound(
            repairTombstone(id: repairLiveFifteenID, hlcTime: 1_000),
            syncedTable: repairItemsTable(), storage: storage)
        rows = try await repairItemRows(storage, id: repairLiveFifteenID)
        #expect(rows.count == 1, "a stale delete below the repaired HLC must be rejected")

        try await fresh.applyInbound(
            repairUpsert(id: repairLiveFifteenID, note: "newer-upsert", hlcTime: 2_000_000_000_000),
            syncedTable: repairItemsTable(), storage: storage)
        rows = try await repairItemRows(storage, id: repairLiveFifteenID)
        #expect(rows.first?["note"] == .text("newer-upsert"),
                "a newer upsert still applies, so the gate orders writes rather than blocking all of them")
    }

    @Test("repaired tombstone rejects a stale resurrect and accepts a newer recreate in a fresh actor")
    func repairedTombstoneFencesResurrection() async throws {
        let storage = try await repairLegacyEstate()
        try await CKSideSchema.ensure(storage: storage)
        try await CKSideSchema.backfillSyncHLCWireIfNeeded(storage: storage)

        let fresh = CloudKitStateActor(containerIdentifier: nil)

        try await fresh.applyInbound(
            repairUpsert(id: repairTombThreeID, note: "stale-resurrect", hlcTime: 1_000),
            syncedTable: repairItemsTable(), storage: storage)
        var rows = try await repairItemRows(storage, id: repairTombThreeID)
        #expect(rows.isEmpty, "a stale insert below the repaired tombstone HLC must be gated")

        try await fresh.applyInbound(
            repairUpsert(id: repairTombThreeID, note: "recreated", hlcTime: 2_000_000_000_000),
            syncedTable: repairItemsTable(), storage: storage)
        rows = try await repairItemRows(storage, id: repairTombThreeID)
        #expect(rows.count == 1 && rows.first?["note"] == .text("recreated"),
                "a newer insert above the repaired tombstone HLC recreates the row")
    }
}
