// AuditChronologyRepairTests.swift
//
// S-72 upgrade check: `SQLiteStorage.repairAuditChronology(now:)`.
//
// An estate whose chronological audit indexes were installed while the HLC
// columns did not yet exist holds literal entries for those columns, and the
// shipped backfill left zero-sentinel rows behind. Historical bad-index fixtures
// are checked-in bytes copied to scratch; repair runs on DQS-off SQLiteStorage
// without an ordinary schema open changing the fixture.
// NULL-component and healthy-row fixture builders use DQS off; the healthy-estate
// no-op test uses the ordinary schema-open and audit-append paths.
//
// Chronological reads go through the shipped audit log. The no-write gates
// measure two things. sqlite3_total_changes on the repair connection counts row
// changes, including changes later rolled back. data_version and schema_version,
// read by a second connection, expose committed data and schema changes, DDL
// included, so they cover what total_changes misses.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

@Suite("Audit chronology repair: S-72 upgrade check", .persistenceScratchDirectory)
struct AuditChronologyRepairTests {

    // MARK: - Tests

    /// Vector 1. The historical shape is found from the stored index entries, not from
    /// metadata. The repair recovers the two missed zero sentinels, rebuilds both
    /// chronological indexes, and leaves the intact rows as they were. The repair
    /// connection stays DQS-off.
    @Test func historicalShapeIsDetectedAndRepairedExactly() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let rows = try Self.buildHistoricalEstate(at: url)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection

        // Before the repair the stored entries disagree with the table, and the covering
        // plan still reads those stored entries, so the damage is in the index itself.
        let integrityBefore = try Self.integrityResult(connection)
        #expect(integrityBefore != "ok", "the historical shape must fail integrity_check; got \(integrityBefore)")
        for index in Self.chronoIndexNames {
            let mismatches = try Self.mismatchCount(connection, index: index)
            #expect(mismatches > 0, "\(index) must hold entries that disagree with the table before repair")
            let covering = try Self.usesCoveringIndex(connection, index)
            #expect(covering, "the covering plan must read \(index) before repair")
        }

        let report = try await storage.repairAuditChronology(now: Self.fixedRepairNow)
        #expect(report.rowsRepaired == 2,
                "the two zero sentinels with nonzero packed values are missed; got \(report.rowsRepaired)")
        #expect(report.rebuiltIndexes == Self.chronoIndexNames,
                "both indexes hold stale entries, reported in lexical order; got \(report.rebuiltIndexes)")

        let integrityAfter = try Self.integrityResult(connection)
        #expect(integrityAfter == "ok", "integrity_check must pass after repair; got \(integrityAfter)")
        for index in Self.chronoIndexNames {
            let mismatches = try Self.mismatchCount(connection, index: index)
            #expect(mismatches == 0, "\(index) must agree with the table after repair; \(mismatches) entries differ")
            let covering = try Self.usesCoveringIndex(connection, index)
            #expect(covering, "the covering plan must read \(index) after repair")
        }

        let zeroPacked = try Self.splitValues(connection, rows.zeroPacked)
        #expect(zeroPacked == [0, 0, 0], "a packed-zero row stays at (0, 0, 0); got \(zeroPacked)")
        let physicalZero = try Self.splitValues(connection, rows.physicalZero)
        #expect(physicalZero == [0, 2, 1],
                "a physical-zero row with nonzero logical and node is intact; got \(physicalZero)")
        let missedSecond = try Self.splitValues(connection, rows.missedSecond)
        #expect(missedSecond == [42, 1, 2], "the second missed sentinel must decode; got \(missedSecond)")
        let missedFirst = try Self.splitValues(connection, rows.missedFirst)
        #expect(missedFirst == [1_000_000_000_000, 3, 7], "the first missed sentinel must decode; got \(missedFirst)")
        let fullWidth = try Self.splitValues(connection, rows.fullWidth)
        #expect(fullWidth == [1_700_000_000_000_000, 7, 3],
                "a full-width modern tuple must be left as it was; got \(fullWidth)")

        let handle = try #require(connection.handle, "the repair connection has no handle")
        let dqs = try Self.dqsState(handle)
        #expect(dqs.dml == 0 && dqs.ddl == 0,
                "the repair connection must stay DQS-off; it reports dml=\(dqs.dml) ddl=\(dqs.ddl)")

        await storage.close()
    }

    /// Vector 1, read side. After the repair the shipped log returns every event in
    /// chronological order, cursor paging visits each event exactly once, and a row's
    /// history decodes to the restored tuple.
    @Test func repairedEstateReadsInChronologicalOrderThroughTheShippedLog() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let rows = try Self.buildHistoricalEstate(at: url)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        _ = try await storage.repairAuditChronology(now: Self.fixedRepairNow)

        let everything = try await storage.auditLog.iterate(after: nil, rowID: nil, limit: 100)
        #expect(everything.map(\.hlc) == Self.historicalChronology,
                "the global read must follow chronological order; got \(everything.map(\.hlc))")

        // Two events a page, each page resuming after the last HLC of the page before.
        var paged: [HLC] = []
        var cursor: HLC? = nil
        for _ in 0..<10 {
            let page = try await storage.auditLog.iterate(after: cursor, rowID: nil, limit: 2)
            if page.isEmpty { break }
            paged += page.map(\.hlc)
            cursor = page.last?.hlc
        }
        #expect(paged == Self.historicalChronology,
                "cursor paging must visit each event once, in order; got \(paged)")

        let missedFirst = try await storage.auditLog.eventsForRow(rows.missedFirst)
        #expect(missedFirst.map(\.hlc) == [HLC(physicalTime: 1_000_000_000_000, logicalCount: 3, nodeID: 7)],
                "the row history must decode the restored tuple; got \(missedFirst.map(\.hlc))")
        let missedSecond = try await storage.auditLog.eventsForRow(rows.missedSecond)
        #expect(missedSecond.map(\.hlc) == [HLC(physicalTime: 42, logicalCount: 1, nodeID: 2)],
                "the row history must decode the restored tuple; got \(missedSecond.map(\.hlc))")

        await storage.close()
    }

    /// Vector 3. A repeated repair on a repaired estate reports nothing and writes nothing.
    @Test func repeatedRepairOnARepairedEstateWritesNothing() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        _ = try Self.buildHistoricalEstate(at: url)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        _ = try await storage.repairAuditChronology(now: Self.fixedRepairNow)
        let before = try await Self.writeProbe(storage, observer: observer)
        let repeated = try await storage.repairAuditChronology(now: Self.fixedRepairNow)
        let after = try await Self.writeProbe(storage, observer: observer)

        #expect(repeated.rowsRepaired == 0 && repeated.rebuiltIndexes.isEmpty,
                "a repaired estate reports nothing; got \(repeated.rowsRepaired) and \(repeated.rebuiltIndexes)")
        #expect(after == before, "a repeated repair must write nothing; \(before) became \(after)")

        observer.close()
        await storage.close()
    }

    /// Vector 3, healthy side. An estate written through the shipped path, including a
    /// legitimate physical-zero tuple with a nonzero packed value and a complete
    /// packed-zero tuple, is a no-op and writes nothing.
    @Test func healthyEstateRepairWritesNothing() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        try await storage.open(schema: SchemaDeclaration(kitID: "AuditChronologyRepair", version: 1, tables: []))
        let row = UUID()
        let stamps = [
            HLC(physicalTime: 1_700_000_000_000_000, logicalCount: Int32.max, nodeID: Int32.max),
            HLC(physicalTime: 0, logicalCount: 2, nodeID: 1),
            // Both components exceed packed recovery's 16-bit logical / signed-8-bit
            // node widths: a complete physical-zero tuple must never be re-decoded.
            HLC(physicalTime: 0, logicalCount: Int32.max, nodeID: Int32.max),
            HLC(physicalTime: 0, logicalCount: 0, nodeID: 0),
        ]
        for stamp in stamps {
            try await storage.auditLog.append(Self.auditEvent(row: row, hlc: stamp))
        }
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)
        let before = try await Self.writeProbe(storage, observer: observer)

        let report = try await storage.repairAuditChronology(now: Self.fixedRepairNow)
        let after = try await Self.writeProbe(storage, observer: observer)

        #expect(report.rowsRepaired == 0 && report.rebuiltIndexes.isEmpty,
                "a healthy estate reports nothing; got \(report.rowsRepaired) and \(report.rebuiltIndexes)")
        #expect(after == before, "a healthy repair must write nothing; \(before) became \(after)")
        let preserved = try await storage.auditLog.eventsForRow(row)
        #expect(preserved.map(\.hlc) == stamps.sorted(),
                "all intact tuples, including physical-zero full-width components, must survive exactly; got \(preserved.map(\.hlc))")
        let integrity = try Self.integrityResult(connection)
        #expect(integrity == "ok", "a healthy estate must pass integrity_check; got \(integrity)")

        observer.close()
        await storage.close()
    }

    /// Vector 2. A NULL in any one chronological component restores the whole tuple from
    /// the packed value, including the components that were not NULL. Rows that are
    /// intact in the same estate stay as they were, and the indexes, which agree with
    /// the rows, are not rebuilt.
    @Test(arguments: AuditChronologyRepairTests.nullCases)
    func nullChronoComponentRecoversTheWholeTuple(_ nullCase: NullCase) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let rows = try Self.buildNullEstate(at: url, nullCase: nullCase)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection

        let report = try await storage.repairAuditChronology(now: Self.fixedRepairNow)
        #expect(report.rowsRepaired == 1,
                "only the NULL-component row is damaged; got \(report.rowsRepaired)")
        #expect(report.rebuiltIndexes.isEmpty,
                "the indexes agree with the rows, so none is rebuilt; got \(report.rebuiltIndexes)")

        let decoded = try await storage.auditLog.eventsForRow(rows.target)
        #expect(decoded.map(\.hlc) == [nullCase.expected],
                "the row must decode to \(nullCase.expected); got \(decoded.map(\.hlc))")

        let nullComponents = try Self.scalarValue(
            connection,
            "SELECT COUNT(*) FROM \"_storagekit_audit\" WHERE \"physical_time\" IS NULL OR \"logical_count\" IS NULL OR \"node_id\" IS NULL")
        #expect(nullComponents == 0, "no chronological component may stay NULL; \(nullComponents) rows do")

        let zeroPacked = try await storage.auditLog.eventsForRow(rows.zeroPacked)
        #expect(zeroPacked.map(\.hlc) == [HLC(physicalTime: 0, logicalCount: 0, nodeID: 0)],
                "a complete packed-zero row must be preserved; got \(zeroPacked.map(\.hlc))")
        let physicalZero = try await storage.auditLog.eventsForRow(rows.physicalZero)
        #expect(physicalZero.map(\.hlc) == [HLC(physicalTime: 0, logicalCount: 2, nodeID: 1)],
                "a physical-zero row with nonzero logical and node must be preserved; got \(physicalZero.map(\.hlc))")
        let fullWidth = try await storage.auditLog.eventsForRow(rows.fullWidth)
        #expect(fullWidth.map(\.hlc) == [HLC(physicalTime: 1_700_000_000_000_000, logicalCount: 7, nodeID: 3)],
                "a full-width modern tuple must be preserved; got \(fullWidth.map(\.hlc))")

        let integrity = try Self.integrityResult(connection)
        #expect(integrity == "ok", "integrity_check must pass after repair; got \(integrity)")

        await storage.close()
    }
}
