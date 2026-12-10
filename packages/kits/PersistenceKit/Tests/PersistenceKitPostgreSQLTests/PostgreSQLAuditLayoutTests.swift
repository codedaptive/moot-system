// PostgreSQLAuditLayoutTests.swift
//
// PostgreSQL `_storagekit_audit`: one layout in both ports (ruling R-35,
// PERSISTENCEKIT_SPEC B-10).
//
// - The backend writes the shared audit layout: uppercase UUID TEXT ids, the packed
//   `hlc` next to the split HLC columns, the shared column names and both
//   chronological indexes.
// - An audit table with the older layout (`hlc_packed`) is refused at open and at
//   migrate(to:) with a fix-it naming `mootx01 upgrade`, and left as it was. The one
//   exemption is the audit-layout ladder (`PostgreSQLStorage.auditLayoutLadder()`),
//   which converts the table in place through migrate(to:) and keeps its rows.
// - `crossPortAuditStep` is the half of the cross-port test that the
//   `scripts/pg-audit-cross-port.sh` driver runs.

import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Foundation
import PersistenceKit
import SubstrateTypes
import Testing

@Suite("PostgreSQL audit layout: the hlc_packed layout is refused and converted by the ladder")
struct PostgreSQLAuditLayoutTests {

    /// Writes the shared layout.
    @Test(.freshPostgreSQLDatabase) func writesTheSharedLayout() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await withStorage(url) { storage in
            try await storage.open(schema: Self.schema)
            let event = Self.crossPortEvent(2)
            try await storage.auditLog.append(event)

            #expect(try await auditColumns(url) == Self.sharedAuditColumns)
            #expect(try await PostgreSQLTestDatabase.strings(
                "SELECT indexname::text FROM pg_indexes WHERE schemaname = 'moot' AND tablename = '_storagekit_audit' ORDER BY indexname",
                in: url) == Self.sharedAuditIndexes)
            // Ids are uppercase UUID text, as written and filtered.
            #expect(try await PostgreSQLTestDatabase.strings(
                "SELECT event_id || ' ' || row_id || ' ' || hlc::text || ' ' || physical_time::text FROM moot._storagekit_audit",
                in: url) == ["\(event.eventID.uuidString) \(event.rowId.uuidString) \(Int64(bitPattern: event.hlc.packed)) \(event.hlc.physicalTime)"])
            #expect(fields(try await storage.auditLog.eventsForRow(event.rowId)) == fields([event]))
        }
    }

    /// The cursor is exclusive and orders on the split columns: two events in
    /// one millisecond sort by logical count, which the packed value does not
    /// preserve (its node byte sits above the logical count).
    @Test(.freshPostgreSQLDatabase) func iterateOrdersOnTheSplitHLCColumns() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await withStorage(url) { storage in
            try await storage.open(schema: Self.schema)
            let base = Self.crossPortEvent(1)
            func at(_ logical: Int32, node: Int32) -> AuditEvent {
                AuditEvent(eventID: UUID(), estateUuid: base.estateUuid, rowId: base.rowId,
                           hlc: HLC(physicalTime: 1_760_000_000_500, logicalCount: logical, nodeID: node),
                           verb: "store", beforeBitmaps: nil, afterBitmaps: (1, 2, 3), beforeLatticeAnchor: nil,
                           afterLatticeAnchor: LatticeAnchor(udcCode: 0, qidPointer: 0), actor: "swift")
            }
            let first = at(1, node: 9), second = at(2, node: 1)
            try await storage.auditLog.append(second)
            try await storage.auditLog.append(first)
            #expect(fields(try await storage.auditLog.iterate(after: nil, rowID: nil, limit: 10)) == fields([first, second]))
            #expect(fields(try await storage.auditLog.iterate(after: first.hlc, rowID: nil, limit: 10)) == fields([second]))
        }
    }

    @Test(.freshPostgreSQLDatabase) func packedLayoutAuditTableIsRefusedAtOpenAndLeftUnchanged() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await createPackedLayoutTable(url, withReason: true)
        let before = try await auditColumns(url)
        try await withStorage(url) { storage in
            do {
                try await storage.open(schema: Self.schema)
                Issue.record("open must refuse a packed-layout audit table")
            } catch StorageError.backendUnavailable(let reason) {
                #expect(reason.contains("mootx01 upgrade"))
                #expect(reason.contains("hlc_packed"))
            }
            // Parity with the Rust port, which refuses the same declaration at migrate.
            do {
                try await storage.migrate(to: Self.schema)
                Issue.record("migrate must refuse a packed-layout audit table for any declaration but the ladder")
            } catch StorageError.backendUnavailable(let reason) {
                #expect(reason.contains("mootx01 upgrade"))
            }
        }
        #expect(try await auditColumns(url) == before, "a refused open or migrate must not touch the table")
    }

    /// The ladder converts a packed-layout table in place through the public
    /// `migrate(to:)` entry point that `mootx01 upgrade` calls, and keeps its rows.
    /// The converted table must match a fresh estate's column for column and index
    /// for index, and the legacy row must read back field for field once the
    /// estate opens. A later append must sort after the converted row.
    @Test(.freshPostgreSQLDatabase) func ladderConvertsAPackedLayoutTableKeepingItsRows() async throws {
        guard let url = PostgreSQLTestDatabase.url, let base = PostgreSQLTestDatabase.baseURL else { return }
        let legacy = Self.legacyEvent()
        try await createPackedLayoutTable(url, withReason: true)
        try await insertPackedLayoutRow(url, legacy, withReason: true)

        try await withStorage(url) { storage in
            try await storage.migrate(to: PostgreSQLStorage.auditLayoutLadder())
            #expect(try await storage.currentSchemaVersion(for: PostgreSQLStorage.auditLayoutKitID) == 1)
            #expect(try await auditColumns(url) == Self.sharedAuditColumns, "the converted table has the shared columns, with TEXT ids")
            #expect(try await PostgreSQLTestDatabase.strings(
                "SELECT indexname::text FROM pg_indexes WHERE schemaname = 'moot' AND tablename = '_storagekit_audit' ORDER BY indexname",
                in: url) == Self.sharedAuditIndexes)

            let fresh = try await freshAuditDefinitions(base: base)
            let converted = try await auditDefinitions(url)
            #expect(converted.columns == fresh.columns, "the converted columns equal a fresh estate's")
            #expect(converted.indexes == fresh.indexes, "the converted indexes equal a fresh estate's")

            try await storage.open(schema: Self.schema)
            #expect(fields(try await storage.auditLog.eventsForRow(legacy.rowId)) == fields([legacy]),
                    "the converted row reads back field for field")

            let later = AuditEvent(
                estateUuid: legacy.estateUuid, rowId: legacy.rowId,
                hlc: HLC(physicalTime: 1_000_000_000_124, logicalCount: 0, nodeID: 1),
                verb: legacy.verb, beforeBitmaps: legacy.beforeBitmaps, afterBitmaps: legacy.afterBitmaps,
                beforeLatticeAnchor: legacy.beforeLatticeAnchor, afterLatticeAnchor: legacy.afterLatticeAnchor,
                actor: "converted-layout-row", reason: nil)
            try await storage.auditLog.append(later)
            #expect(fields(try await storage.auditLog.iterate(after: legacy.hlc, rowID: nil, limit: 10)) == fields([later]))
            #expect(fields(try await storage.auditLog.eventsForRow(legacy.rowId)) == fields([legacy, later]))
        }
    }

    /// A legacy `hlc_packed` table without a `reason` column converts too: the hop
    /// adds the column, and its row reads back with no reason.
    @Test(.freshPostgreSQLDatabase) func ladderConvertsATableWithoutReason() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let legacy = Self.legacyEvent(reason: nil)
        try await createPackedLayoutTable(url, withReason: false)
        try await insertPackedLayoutRow(url, legacy, withReason: false)

        try await withStorage(url) { storage in
            try await storage.migrate(to: PostgreSQLStorage.auditLayoutLadder())
            #expect(try await auditColumns(url).contains("reason:text"), "the hop itself adds reason, before any other open")
            try await storage.open(schema: Self.schema)
            #expect(fields(try await storage.auditLog.eventsForRow(legacy.rowId)) == fields([legacy]))
        }
    }

    /// On a table already in the shared layout the ladder changes nothing, and
    /// running it twice is the same as running it once.
    @Test(.freshPostgreSQLDatabase) func ladderIsANoOpOnTheCurrentLayout() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await withStorage(url) { storage in
            try await storage.open(schema: Self.schema)
            let event = Self.crossPortEvent(2)
            try await storage.auditLog.append(event)
            let definitions = try await auditColumnDefinitions(url)

            try await storage.migrate(to: PostgreSQLStorage.auditLayoutLadder())
            try await storage.migrate(to: PostgreSQLStorage.auditLayoutLadder())
            #expect(try await storage.currentSchemaVersion(for: PostgreSQLStorage.auditLayoutKitID) == 1)
            #expect(try await auditColumns(url) == Self.sharedAuditColumns)
            #expect(try await auditColumnDefinitions(url) == definitions, "the ladder leaves the shared layout as it was")
            #expect(fields(try await storage.auditLog.eventsForRow(event.rowId)) == fields([event]))
        }
    }

    /// An HLC-typed row column round-trips through `HLC.packed` and
    /// `HLC(packed:)`, at values a different bit split reads back wrong: a
    /// negative node id, a logical count above 12 bits and a physical time
    /// above 16 bits.
    @Test(.freshPostgreSQLDatabase) func hlcColumnRoundTripsThroughPacked() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await withStorage(url) { storage in
            try await storage.open(schema: SchemaDeclaration(
                kitID: "PostgresHlcColumn", version: 1,
                tables: [TableDeclaration(name: "hlc_items", columns: [.text("id"), .hlc("stamp")], primaryKey: ["id"])]))
            let cases = [
                HLC(physicalTime: 1_000_000_000_123, logicalCount: 4_097, nodeID: -3),
                HLC(physicalTime: 65_537, logicalCount: 0, nodeID: 127),
                HLC(physicalTime: 0, logicalCount: 65_535, nodeID: -128),
            ]
            for (i, h) in cases.enumerated() {
                _ = try await storage.rowStore.insert(table: "hlc_items", values: ["id": .text("\(i)"), "stamp": .hlc(h)])
            }
            let rows = try await storage.rowStore.query(table: "hlc_items", where: nil,
                orderBy: [OrderClause(column: Column(table: "hlc_items", name: "id"), direction: .ascending)],
                limit: nil, offset: nil)
            for (i, h) in cases.enumerated() {
                guard case .hlc(let read)? = rows[i]["stamp"] else {
                    Issue.record("case \(i): expected an HLC, got \(String(describing: rows[i]["stamp"]))")
                    continue
                }
                #expect(read.packed == h.packed, "case \(i): the stored value is HLC.packed")
                #expect(read.physicalTime == h.physicalTime && read.logicalCount == h.logicalCount && read.nodeID == h.nodeID,
                        "case \(i): every field reads back")
            }
        }
    }
}
