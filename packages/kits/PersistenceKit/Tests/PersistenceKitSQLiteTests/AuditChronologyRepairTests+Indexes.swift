// AuditChronologyRepairTests+Indexes.swift
// AuditChronologyRepairTests, vectors 4 to 6: index rebuilds, the induced-failure rollback and the covering-index plans.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    /// Vector 4. One stale index with healthy rows: that index alone is rebuilt, no row is
    /// written, and the report names only the index that was rebuilt. The other index,
    /// built after the columns, is left as it is.
    @Test(arguments: StaleIndex.allCases)
    func staleIndexAloneIsRebuiltWithoutWritingARow(_ stale: StaleIndex) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildSingleStaleIndexEstate(at: url, stale: stale)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let staleBefore = try Self.mismatchCount(connection, index: stale.name)
        #expect(staleBefore > 0, "\(stale.name) must hold entries that disagree with the table")
        let healthyBefore = try Self.mismatchCount(connection, index: stale.other.name)
        #expect(healthyBefore == 0, "\(stale.other.name) must agree with the table; \(healthyBefore) entries differ")
        let before = try await Self.writeProbe(storage, observer: observer)

        let report = try await storage.repairAuditChronology(now: Self.fixedRepairNow)
        let after = try await Self.writeProbe(storage, observer: observer)

        #expect(report.rowsRepaired == 0, "no row is damaged; got \(report.rowsRepaired)")
        #expect(report.rebuiltIndexes == [stale.name],
                "only the stale index is rebuilt and reported; got \(report.rebuiltIndexes)")
        #expect(after.totalChanges == before.totalChanges,
                "an index rebuild writes no row; total_changes moved from \(before.totalChanges) to \(after.totalChanges)")
        let staleAfter = try Self.mismatchCount(connection, index: stale.name)
        #expect(staleAfter == 0, "\(stale.name) must agree with the table after repair; \(staleAfter) entries differ")
        let integrity = try Self.integrityResult(connection)
        #expect(integrity == "ok", "integrity_check must pass after repair; got \(integrity)")

        observer.close()
        await storage.close()
    }

    /// Vector 4. A missing chronological index is rebuilt, and the report names it.
    @Test func missingChronoIndexIsRebuilt() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildHealthyRowsEstate(at: url, chronoIndexDDL: nil)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection

        let existsBefore = try Self.scalarValue(connection, Self.indexCountSQL(Self.chronoIndexName))
        #expect(existsBefore == 0, "the fixture must lack \(Self.chronoIndexName)")

        let report = try await storage.repairAuditChronology(now: Self.fixedRepairNow)
        #expect(report.rowsRepaired == 0, "no row is damaged; got \(report.rowsRepaired)")
        #expect(report.rebuiltIndexes == [Self.chronoIndexName],
                "the missing index is rebuilt and reported; got \(report.rebuiltIndexes)")

        let existsAfter = try Self.scalarValue(connection, Self.indexCountSQL(Self.chronoIndexName))
        #expect(existsAfter == 1, "the rebuilt index must exist; \(existsAfter) found")
        let covering = try Self.usesCoveringIndex(connection, Self.chronoIndexName)
        #expect(covering, "the covering plan must read the rebuilt index")
        let integrity = try Self.integrityResult(connection)
        #expect(integrity == "ok", "integrity_check must pass after repair; got \(integrity)")

        await storage.close()
    }

    /// Vector 4. A chronological index with the right name and the wrong columns is found
    /// by its structure, not by its entries, and is rebuilt with the shipped columns.
    @Test func wrongCoverageChronoIndexIsRebuilt() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildHealthyRowsEstate(at: url, chronoIndexDDL: Self.wrongCoverageChronoDDL)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection

        let columnsBefore = try Self.textRows(
            connection, "SELECT name FROM pragma_index_info('\(Self.chronoIndexName)') ORDER BY seqno")
        #expect(columnsBefore == ["physical_time", "logical_count"],
                "the fixture's index must cover the wrong columns; it covers \(columnsBefore)")

        let report = try await storage.repairAuditChronology(now: Self.fixedRepairNow)
        #expect(report.rowsRepaired == 0, "no row is damaged; got \(report.rowsRepaired)")
        #expect(report.rebuiltIndexes == [Self.chronoIndexName],
                "the wrongly covered index is rebuilt and reported; got \(report.rebuiltIndexes)")

        let columnsAfter = try Self.textRows(
            connection, "SELECT name FROM pragma_index_info('\(Self.chronoIndexName)') ORDER BY seqno")
        #expect(columnsAfter == ["physical_time", "logical_count", "node_id"],
                "the rebuilt index must cover the shipped columns; it covers \(columnsAfter)")
        let covering = try Self.usesCoveringIndex(connection, Self.chronoIndexName)
        #expect(covering, "the covering plan must read the rebuilt index")
        let mismatches = try Self.mismatchCount(connection, index: Self.chronoIndexName)
        #expect(mismatches == 0, "the rebuilt index must agree with the table; \(mismatches) entries differ")

        await storage.close()
    }

    /// Vector 4, row side. A zero-sentinel row under indexes that agree with it is damage
    /// the indexes cannot show. The repair fixes the row, and the indexes stay as they are.
    @Test func rowOnlyDamageLeavesHealthyIndexesAlone() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let damaged = try Self.buildRowOnlyDamageEstate(at: url)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection

        let integrityBefore = try Self.integrityResult(connection)
        #expect(integrityBefore == "ok",
                "the indexes must agree with the rows before repair, so only the rows are damaged; got \(integrityBefore)")

        let report = try await storage.repairAuditChronology(now: Self.fixedRepairNow)
        #expect(report.rowsRepaired == 1, "exactly the zero-sentinel row is damaged; got \(report.rowsRepaired)")
        #expect(report.rebuiltIndexes.isEmpty,
                "the indexes agree with the rows, so none is rebuilt; got \(report.rebuiltIndexes)")

        let decoded = try await storage.auditLog.eventsForRow(damaged)
        #expect(decoded.map(\.hlc) == [HLC(physicalTime: 1_000_000_000_000, logicalCount: 3, nodeID: 7)],
                "the damaged row must decode to its packed tuple; got \(decoded.map(\.hlc))")
        for index in Self.chronoIndexNames {
            let mismatches = try Self.mismatchCount(connection, index: index)
            #expect(mismatches == 0, "\(index) must still agree with the table; \(mismatches) entries differ")
        }

        await storage.close()
    }

    /// Vector 5, rollback. The repair rebuilds the stale indexes and then fails its first
    /// row UPDATE, which a BEFORE UPDATE trigger forces. The failure must propagate. The
    /// index rebuild and any row change must roll back, so the stale entries and the zero
    /// sentinels are still present afterwards. RAISE(ABORT) ends only the failing
    /// statement, so this test fails if the repair leaves the index rebuild in place.
    /// The append-only and UNIQUE messages are parity vectors for the BackendError contract.
    @Test(arguments: ["induced repair failure", "pk-chrono append-only abort", "pk-chrono UNIQUE abort"])
    func inducedFailureRollsBackTheIndexRebuildAndTheRowUpdates(_ abortMessage: String) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let rows = try Self.buildHistoricalEstate(at: url)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        try connection.exec("""
            CREATE TRIGGER "pk_repair_abort" BEFORE UPDATE ON "_storagekit_audit"
            BEGIN SELECT RAISE(ABORT, '\(abortMessage)'); END
            """)
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let chronoBefore = try Self.mismatchCount(connection, index: Self.chronoIndexName)
        let rowChronoBefore = try Self.mismatchCount(connection, index: Self.rowChronoIndexName)
        #expect(chronoBefore > 0 && rowChronoBefore > 0,
                "both indexes must be stale before the induced failure; got \(chronoBefore) and \(rowChronoBefore)")
        let integrityBefore = try Self.integrityResult(connection)
        let before = try await Self.writeProbe(storage, observer: observer)

        let failure = await Self.repairFailure(storage, now: Self.fixedRepairNow)
        // This marker comes only from the UPDATE trigger. An earlier schema-lock
        // failure would not prove that the stale indexes were rebuilt before UPDATE.
        if case let .backendError(underlying)? = failure as? StorageError {
            #expect(underlying.hasSuffix(": \(abortMessage)"),
                    "the pk_repair_abort trigger must propagate \(abortMessage) after the index rebuilds; got \(underlying)")
        } else {
            Issue.record("the abort trigger must propagate backendError; got \(String(describing: failure))")
        }

        let chronoAfter = try Self.mismatchCount(connection, index: Self.chronoIndexName)
        #expect(chronoAfter == chronoBefore,
                "the chronological index rebuild must roll back; mismatches went from \(chronoBefore) to \(chronoAfter)")
        let rowChronoAfter = try Self.mismatchCount(connection, index: Self.rowChronoIndexName)
        #expect(rowChronoAfter == rowChronoBefore,
                "the row chronological index rebuild must roll back; mismatches went from \(rowChronoBefore) to \(rowChronoAfter)")
        let integrityAfter = try Self.integrityResult(connection)
        #expect(integrityAfter != "ok" && integrityAfter == integrityBefore,
                "the stale state must survive the rollback; integrity went from \(integrityBefore) to \(integrityAfter)")
        for missed in [rows.missedFirst, rows.missedSecond] {
            let split = try Self.splitValues(connection, missed)
            #expect(split == [0, 0, 0], "the row UPDATE must roll back; the sentinel reads \(split)")
        }

        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "a rolled-back repair must leave no write behind; \(before) became \(after)")

        observer.close()
        await storage.close()
    }

    /// Vector 6. The planner must read the actual stored entries of each chronological
    /// index through a covering scan for the projections the repair compares, and the
    /// projection must not fall back to the table.
    @Test func explainPinsCoveringIndexScansForBothChronologicalProjections() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        _ = try Self.buildHistoricalEstate(at: url)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        _ = try await storage.repairAuditChronology(now: Self.fixedRepairNow)
        let connection = await storage.backend.connection

        for index in Self.chronoIndexNames {
            let plan = try Self.planDetails(connection, Self.indexedSelect(index))
            let covering = plan.contains { $0.contains("COVERING INDEX \(index)") }
            #expect(covering, "the projection must scan \(index) as a COVERING INDEX; plan: \(plan)")
        }

        await storage.close()
    }
}
