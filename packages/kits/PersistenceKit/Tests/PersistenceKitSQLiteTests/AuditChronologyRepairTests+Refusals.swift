// AuditChronologyRepairTests+Refusals.swift
// AuditChronologyRepairTests, vector 5 and S-97: the inputs the repair refuses before any write.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    /// Vector 5. A NULL packed value refuses the repair before any repair DML or DDL.
    /// The stale index stays stale and the NULL-packed row stays NULL; the write probe
    /// also verifies an unchanged row-change counter and no committed data/schema changes.
    @Test(arguments: RefusalShape.allCases)
    func nullPackedSourceRefusesBeforeAnyWrite(_ shape: RefusalShape) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildRefusalEstate(at: url, shape: shape)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let mismatchBefore = try Self.mismatchCount(connection, index: Self.chronoIndexName)
        #expect(mismatchBefore > 0,
                "the stale chronological index must be present, or the no-DDL check proves nothing")
        let before = try await Self.writeProbe(storage, observer: observer)

        let failure = await Self.repairFailure(storage, now: Self.fixedRepairNow)
        #expect((failure as? StorageError) == .corruptStoredValue(
            table: "_storagekit_audit", column: "hlc", storedText: "NULL"),
                "a NULL packed hlc must identify the corrupt source and literal NULL; got \(String(describing: failure))")

        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "a refused repair must not write; \(before) became \(after)")
        let mismatchAfter = try Self.mismatchCount(connection, index: Self.chronoIndexName)
        #expect(mismatchAfter == mismatchBefore,
                "a refused repair must not touch the index; mismatches went from \(mismatchBefore) to \(mismatchAfter)")
        let nullRows = try Self.scalarValue(connection, "SELECT COUNT(*) FROM \"_storagekit_audit\" WHERE \"hlc\" IS NULL")
        #expect(nullRows == 1, "the NULL-packed row must be left as it was; \(nullRows) NULL rows remain")

        observer.close()
        await storage.close()
    }

    /// S-97. A packed `hlc` whose storage class is not INTEGER refuses before repair DML/DDL.
    /// Without that guard, the stale chronological index and eligible zero-sentinel row would
    /// need repair. The damaged row has a complete nonzero split tuple, so only its packed
    /// value is wrong. The refusal reports SQLite `quote()` of that value and leaves it intact.
    @Test(arguments: AuditChronologyRepairTests.nonIntegerPackedCases)
    func nonIntegerPackedSourceRefusesBeforeAnyWrite(_ packedCase: NonIntegerPackedCase) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let rows = try Self.buildNonIntegerPackedEstate(at: url, packedLiteral: packedCase.packedLiteral)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let mismatchBefore = try Self.mismatchCount(connection, index: Self.chronoIndexName)
        #expect(mismatchBefore > 0,
                "the stale chronological index must be present, or the no-DDL check proves nothing")
        let storedBefore = try Self.storedHLCQuote(connection, rows.damaged)
        #expect(storedBefore == packedCase.storedText,
                "the fixture must store \(packedCase.storedText); it stores \(storedBefore)")
        let before = try await Self.writeProbe(storage, observer: observer)

        let failure = await Self.repairFailure(storage, now: Self.fixedRepairNow)
        #expect((failure as? StorageError) == .corruptStoredValue(
            table: "_storagekit_audit", column: "hlc", storedText: packedCase.storedText),
                "a non-INTEGER packed hlc must identify the corrupt source and its stored value; got \(String(describing: failure))")

        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "a refused repair must not write; \(before) became \(after)")
        let mismatchAfter = try Self.mismatchCount(connection, index: Self.chronoIndexName)
        #expect(mismatchAfter == mismatchBefore,
                "a refused repair must not touch the index; mismatches went from \(mismatchBefore) to \(mismatchAfter)")
        let storedAfter = try Self.storedHLCQuote(connection, rows.damaged)
        #expect(storedAfter == packedCase.storedText,
                "the non-INTEGER packed hlc must be left as it was; it went from \(storedBefore) to \(storedAfter)")
        let damagedSplit = try Self.tableRowCount(
            connection, rows.damaged,
            matching: "\"physical_time\" = 5 AND \"logical_count\" = 5 AND \"node_id\" = 5")
        #expect(damagedSplit == 1, "the bad row's complete split tuple must be left as it was; \(damagedSplit) rows match")
        let sentinel = try Self.tableRowCount(
            connection, rows.sentinel,
            matching: "\"physical_time\" = 0 AND \"logical_count\" = 0 AND \"node_id\" = 0 AND \"hlc\" = \(Self.packedFirst)")
        #expect(sentinel == 1,
                "the eligible sentinel row must stay a zero sentinel with its packed value; \(sentinel) rows match")

        observer.close()
        await storage.close()
    }

    /// S-97 parity coverage. When REAL and TEXT offenders are inserted in that order,
    /// the refusal names the REAL in the first offending rowid, without any repair writes.
    @Test func firstNonIntegerPackedRowInRowidOrderIsReported() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let rows = try Self.buildNonIntegerPackedEstate(at: url, packedLiteral: "0.5")
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let secondDamaged = UUID()
        try connection.exec(Self.auditInsertSQL(row: secondDamaged, packedLiteral: "'abc'", split: [5, 5, 5]))
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let offendersBefore = try Self.textRows(connection, """
            SELECT quote("hlc") FROM "_storagekit_audit" NOT INDEXED
            WHERE typeof("hlc") != 'integer' ORDER BY rowid
            """)
        #expect(offendersBefore == ["0.5", "'abc'"], "REAL must precede TEXT in rowid order")
        let mismatchesBefore = try Self.chronoIndexNames.map { try Self.mismatchCount(connection, index: $0) }
        #expect(mismatchesBefore.allSatisfy { $0 > 0 }, "both stale indexes must expose repair work")
        let before = try await Self.writeProbe(storage, observer: observer)

        let failure = await Self.repairFailure(storage, now: Self.fixedRepairNow)
        #expect((failure as? StorageError) == .corruptStoredValue(
            table: "_storagekit_audit", column: "hlc", storedText: "0.5"),
                "the first offending row in rowid order must be reported; got \(String(describing: failure))")

        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "a refused repair must not write; \(before) became \(after)")
        let mismatchesAfter = try Self.chronoIndexNames.map { try Self.mismatchCount(connection, index: $0) }
        #expect(mismatchesAfter == mismatchesBefore, "both stale indexes must remain unchanged")
        let firstPacked = try Self.storedHLCQuote(connection, rows.damaged)
        let secondPacked = try Self.storedHLCQuote(connection, secondDamaged)
        #expect(firstPacked == "0.5" && secondPacked == "'abc'", "both offenders keep their packed values")
        for damaged in [rows.damaged, secondDamaged] {
            let intact = try Self.tableRowCount(
                connection, damaged, matching: "\"physical_time\" = 5 AND \"logical_count\" = 5 AND \"node_id\" = 5")
            #expect(intact == 1, "each offender keeps its complete split tuple")
        }
        let sentinel = try Self.tableRowCount(
            connection, rows.sentinel,
            matching: "\"physical_time\" = 0 AND \"logical_count\" = 0 AND \"node_id\" = 0 AND \"hlc\" = \(Self.packedFirst)")
        #expect(sentinel == 1, "the eligible sentinel must remain unchanged")

        observer.close()
        await storage.close()
    }

    /// Vector 5. A store with no audit table refuses, and the refusal creates nothing.
    @Test func missingAuditTableRefusesWithoutCreatingIt() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)
        let objectsBefore = try Self.textRows(connection, "SELECT name FROM sqlite_master ORDER BY name")
        let before = try await Self.writeProbe(storage, observer: observer)

        let failure = await Self.repairFailure(storage, now: Self.fixedRepairNow)
        if case let .invalidQuery(detail)? = failure as? StorageError {
            #expect(detail.contains("_storagekit_audit"),
                    "the refusal must name the missing audit table; got \(detail)")
        } else {
            Issue.record("a missing audit table must refuse with invalidQuery; got \(String(describing: failure))")
        }

        let objectsAfter = try Self.textRows(connection, "SELECT name FROM sqlite_master ORDER BY name")
        #expect(objectsAfter == objectsBefore,
                "the refusal must not create schema objects; \(objectsBefore) became \(objectsAfter)")
        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "a refused repair must not write; \(before) became \(after)")

        observer.close()
        await storage.close()
    }

    /// S-97 parity twin. `_storagekit_audit` present only as a VIEW refuses as a missing
    /// table, and nothing is written. The real table behind the view holds an eligible
    /// sentinel row, so a repair without the real-table guard would have a row to change.
    @Test func auditViewRefusesAsMissingTableBeforeAnyWrite() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildAuditViewEstate(at: url)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let kindBefore = try Self.textRows(connection, "SELECT type FROM sqlite_master WHERE name = '_storagekit_audit'")
        #expect(kindBefore == ["view"], "the fixture must present _storagekit_audit as a view; got \(kindBefore)")
        let objectsBefore = try Self.textRows(connection, "SELECT name FROM sqlite_master ORDER BY name")
        let before = try await Self.writeProbe(storage, observer: observer)

        let failure = await Self.repairFailure(storage, now: Self.fixedRepairNow)
        #expect((failure as? StorageError) == .invalidQuery(detail: "missing audit table _storagekit_audit"),
                "a view named _storagekit_audit must refuse as a missing table; got \(String(describing: failure))")

        let objectsAfter = try Self.textRows(connection, "SELECT name FROM sqlite_master ORDER BY name")
        #expect(objectsAfter == objectsBefore,
                "the refusal must not create or drop schema objects; \(objectsBefore) became \(objectsAfter)")
        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "a refused repair must not write; \(before) became \(after)")

        observer.close()
        await storage.close()
    }

    /// Vector 5. An audit table without `row_id` refuses. The refusal names that invariant
    /// column only: the chronological columns are not required, because the repair adds them.
    /// The table is left exactly as it was.
    @Test func missingRequiredColumnsRefuseBeforeAnyWrite() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildPushEstate(at: url, split: [], hasReason: false, omit: "row_id", rows: [],
                                 packedIndexes: [], chronoIndexes: false)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let columnsBefore = try Self.auditColumns(connection)
        #expect(columnsBefore.contains("row_id") == false,
                "the fixture must lack row_id; it has \(columnsBefore)")
        let before = try await Self.writeProbe(storage, observer: observer)

        let failure = await Self.repairFailure(storage, now: Self.fixedRepairNow)
        if case let .invalidQuery(detail)? = failure as? StorageError {
            #expect(detail.contains("_storagekit_audit"),
                    "the refusal must name the audit table; got \(detail)")
            #expect(detail.contains("row_id"),
                    "the refusal must name the missing invariant column row_id; got \(detail)")
            for column in ["physical_time", "logical_count", "node_id"] {
                #expect(detail.contains(column) == false,
                        "the refusal must not name the chronological column \(column), which the repair adds; got \(detail)")
            }
        } else {
            Issue.record("a missing invariant column must refuse with invalidQuery; got \(String(describing: failure))")
        }

        let columnsAfter = try Self.auditColumns(connection)
        #expect(columnsAfter == columnsBefore,
                "the refusal must not add columns; \(columnsBefore) became \(columnsAfter)")
        let indexCount = try Self.scalarValue(
            connection,
            "SELECT COUNT(*) FROM sqlite_master WHERE type = 'index' AND name IN ('\(Self.chronoIndexName)', '\(Self.rowChronoIndexName)')")
        #expect(indexCount == 0, "the refusal must not create chronological indexes; \(indexCount) exist")
        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "a refused repair must not write; \(before) became \(after)")

        observer.close()
        await storage.close()
    }
}
