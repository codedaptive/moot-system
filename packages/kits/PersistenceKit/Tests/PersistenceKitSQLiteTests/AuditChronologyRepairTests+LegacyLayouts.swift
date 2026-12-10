// AuditChronologyRepairTests+LegacyLayouts.swift
// AuditChronologyRepairTests: explicit repair of legacy layouts, split subsets to timestamp fixed points.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    // MARK: - Explicit repair of legacy layouts

    /// A legacy split layout with any chronological column missing is eligible as a whole:
    /// every row's tuple comes from its packed value, including surviving components and
    /// packed-zero rows. The complete layout keeps intact tuples as they are, full width included.
    @Test(arguments: AuditChronologyRepairTests.SplitLayout.all)
    func push1_missing_split_subsets_recover_entire_tuple(_ layout: SplitLayout) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let rows = Self.pushRows(layout)
        try Self.buildPushEstate(at: url, split: layout.present, hasReason: false, rows: rows,
                                 packedIndexes: Self.packedIndexNames, chronoIndexes: layout.missing.isEmpty)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection

        let outcome = await Self.repairOutcome(storage, now: Self.fixedRepairNow)
        let report = try? outcome.get()
        #expect(report != nil, "\(layout.testDescription) must repair, not refuse; got \(outcome)")
        guard let report else {
            await storage.close()
            return
        }

        let expectedRepaired: Int64 = layout.missing.isEmpty ? 0 : Int64(rows.count)
        #expect(report.rowsRepaired == expectedRepaired,
                "\(layout.testDescription): expected \(expectedRepaired) rows restored, got \(report.rowsRepaired)")
        let expectedRebuilt: [String] = layout.missing.isEmpty ? [] : Self.chronoIndexNames
        #expect(report.rebuiltIndexes == expectedRebuilt,
                "\(layout.testDescription): the report names only chronological indexes; got \(report.rebuiltIndexes)")

        let columns = try Self.auditColumns(connection)
        #expect(columns.contains("reason"), "the repair must add the reason column; columns are \(columns)")
        for column in Self.splitColumnNames {
            #expect(columns.contains(column), "the repair must leave \(column) on the table; columns are \(columns)")
        }
        let indexes = try Self.auditIndexNames(connection)
        for name in Self.packedIndexNames {
            #expect(indexes.contains(name) == false, "the repair must drop packed index \(name); indexes are \(indexes)")
        }
        for row in rows {
            let split = try Self.splitValues(connection, row.id)
            #expect(split == row.expected,
                    "\(layout.testDescription): packed \(row.packedLiteral) must decode to \(row.expected); got \(split)")
        }
        let integrity = try Self.integrityResult(connection)
        #expect(integrity == "ok", "integrity_check must pass after repair; got \(integrity)")

        await storage.close()
    }

    /// A missing invariant column (event_id, hlc or row_id) refuses before any legacy step.
    /// The refusal names the invariant column only, and the legacy steps (reason, split columns,
    /// packed indexes, ledger) are not started.
    @Test(arguments: ["event_id", "hlc", "row_id"])
    func push1_invariant_columns_refuse_before_mutation(_ missing: String) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildPushEstate(at: url, split: [], hasReason: false, omit: missing, rows: [],
                                 packedIndexes: Self.packedIndexNames, chronoIndexes: false,
                                 ledger: Self.integerZeroLedger)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let columnsBefore = try Self.auditColumns(connection)
        let indexesBefore = try Self.auditIndexNames(connection)
        let ledgerBefore = try Self.ledgerLines(connection)
        let before = try await Self.writeProbe(storage, observer: observer)

        let failure = await Self.repairFailure(storage, now: Self.fixedRepairNow)
        if case let .invalidQuery(detail)? = failure as? StorageError {
            #expect(detail.contains(missing), "the refusal must name the missing column \(missing); got \(detail)")
            for legacy in ["physical_time", "logical_count", "node_id", "reason"] {
                #expect(detail.contains(legacy) == false,
                        "the refusal must name only invariant columns; it names \(legacy): \(detail)")
            }
        } else {
            Issue.record("a missing invariant column must refuse with invalidQuery; got \(String(describing: failure))")
        }

        #expect(try Self.auditColumns(connection) == columnsBefore, "the refusal must not add columns")
        #expect(try Self.auditIndexNames(connection) == indexesBefore, "the refusal must not drop or create indexes")
        #expect(try Self.ledgerLines(connection) == ledgerBefore, "the refusal must not normalize the ledger")
        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "a refused repair must not write; \(before) became \(after)")

        observer.close()
        await storage.close()
    }

    /// A NULL, TEXT, REAL or BLOB packed hlc refuses before any legacy step, even though the
    /// reason column, split columns, packed indexes and ledger all still need the repair. The
    /// refusal reports the first offender and leaves every stored value as it was.
    @Test(arguments: AuditChronologyRepairTests.badPackedCases)
    func push1_bad_packed_refuses_before_legacy_mutation(_ packedCase: NonIntegerPackedCase) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let bad = PushRow(id: UUID(), packedLiteral: packedCase.packedLiteral, split: [:], expected: [])
        let good = PushRow(id: UUID(), packedLiteral: "\(Self.packedFirst)", split: [:], expected: [])
        try Self.buildPushEstate(at: url, split: [], hasReason: false, rows: [bad, good],
                                 packedIndexes: Self.packedIndexNames, chronoIndexes: false,
                                 ledger: Self.integerZeroLedger)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let storedBefore = try Self.storedHLCQuote(connection, bad.id)
        #expect(storedBefore == packedCase.storedText,
                "the fixture must store \(packedCase.storedText); it stores \(storedBefore)")
        let columnsBefore = try Self.auditColumns(connection)
        let indexesBefore = try Self.auditIndexNames(connection)
        let ledgerBefore = try Self.ledgerLines(connection)
        let before = try await Self.writeProbe(storage, observer: observer)

        let failure = await Self.repairFailure(storage, now: Self.fixedRepairNow)
        #expect((failure as? StorageError) == .corruptStoredValue(
            table: "_storagekit_audit", column: "hlc", storedText: packedCase.storedText),
                "a bad packed hlc must refuse as the corrupt source; got \(String(describing: failure))")

        #expect(try Self.auditColumns(connection) == columnsBefore,
                "the refusal must not add the reason or split columns")
        #expect(try Self.auditIndexNames(connection) == indexesBefore,
                "the refusal must not drop the packed indexes")
        #expect(try Self.ledgerLines(connection) == ledgerBefore,
                "the refusal must not normalize the ledger")
        let storedAfter = try Self.storedHLCQuote(connection, bad.id)
        #expect(storedAfter == packedCase.storedText,
                "the bad packed hlc must be left as it was; it went from \(storedBefore) to \(storedAfter)")
        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "a refused repair must not write; \(before) became \(after)")

        observer.close()
        await storage.close()
    }

    /// Each legacy step runs once. A reason column alone is added, and each packed index is
    /// dropped on its own. The report names only the HLC rows and chronological indexes, so
    /// neither the reason column nor a packed index appears in it. A second call writes nothing.
    @Test(arguments: PushIndexCase.all)
    func push1_reason_and_packed_indexes_are_idempotent(_ indexCase: PushIndexCase) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildPushEstate(at: url, split: Self.splitColumnNames, hasReason: indexCase.hasReason,
                                 rows: Self.pushRows(SplitLayout(missing: [])),
                                 packedIndexes: indexCase.packedIndexes, chronoIndexes: true)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let first = await Self.repairOutcome(storage, now: Self.fixedRepairNow)
        let firstReport = try? first.get()
        #expect(firstReport != nil, "\(indexCase) must repair, not refuse; got \(first)")
        #expect(firstReport?.rowsRepaired == 0 && firstReport?.rebuiltIndexes.isEmpty == true,
                "\(indexCase): the report names no row and no packed index; got \(first)")

        let columns = try Self.auditColumns(connection)
        #expect(columns.contains("reason"), "\(indexCase): the reason column must exist after repair; columns are \(columns)")
        let indexes = try Self.auditIndexNames(connection)
        for name in Self.packedIndexNames {
            #expect(indexes.contains(name) == false, "\(indexCase): packed index \(name) must be dropped; indexes are \(indexes)")
        }

        let before = try await Self.writeProbe(storage, observer: observer)
        let second = await Self.repairOutcome(storage, now: Self.fixedRepairNow)
        let secondReport = try? second.get()
        #expect(secondReport?.rowsRepaired == 0 && secondReport?.rebuiltIndexes.isEmpty == true,
                "\(indexCase): a repeated repair reports nothing; got \(second)")
        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "\(indexCase): a repeated repair must write nothing; \(before) became \(after)")

        observer.close()
        await storage.close()
    }

    /// The first explicit repair stamps the INTEGER 0 and epoch TEXT sentinels with the supplied
    /// `now`, formatted exactly. It normalizes every other integer epoch-millisecond value as
    /// ordinary open does, and it leaves non-sentinel TEXT alone. A second repair with a different
    /// `now` keeps the first stamp, changes no row, commits nothing and writes no file byte.
    @Test(arguments: AuditChronologyRepairTests.TimestampVector.all)
    func push1_timestamps_reach_fixed_point(_ vector: TimestampVector) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildPushEstate(at: url, split: Self.splitColumnNames, hasReason: true, rows: [],
                                 packedIndexes: [], chronoIndexes: true, ledger: Self.timestampLedger)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let now = ISO8601.date(epochMilliseconds: vector.nowMilliseconds)
        #expect(ISO8601.string(from: now) == vector.stamp,
                "\(vector.nowMilliseconds) ms must format as \(vector.stamp); got \(ISO8601.string(from: now))")
        let first = await Self.repairOutcome(storage, now: now)
        #expect((try? first.get()) != nil, "the ledger repair must succeed; got \(first)")

        let zeroInteger = try Self.ledgerValue(connection, "zero_integer")
        #expect(zeroInteger == "text:\(vector.stamp)",
                "INTEGER 0 must take the supplied instant exactly; got \(zeroInteger)")
        let epochText = try Self.ledgerValue(connection, "epoch_text")
        #expect(epochText == "text:\(vector.stamp)",
                "the epoch TEXT must take the supplied instant exactly; got \(epochText)")

        let positive = try Self.ledgerValue(connection, "positive_ms")
        #expect(positive == "text:2023-11-14T22:13:20.123Z", "positive epoch-ms must normalize exactly; got \(positive)")
        let negative = try Self.ledgerValue(connection, "negative_ms")
        #expect(negative == "text:1969-12-31T23:59:59.999Z", "-1 ms must normalize exactly; got \(negative)")
        let negativeLarge = try Self.ledgerValue(connection, "negative_1001_ms")
        #expect(negativeLarge == "text:1969-12-31T23:59:58.999Z", "-1001 ms must normalize exactly; got \(negativeLarge)")
        let kept = try Self.ledgerValue(connection, "text_kept")
        #expect(kept == "text:2026-01-01T00:00:00.000Z", "non-sentinel TEXT must stay as it was; got \(kept)")

        let ledgerBetween = try Self.ledgerLines(connection)
        let betweenProbe = try await Self.writeProbe(storage, observer: observer)
        let bytesBetween = Self.fileBytes(url)
        // A different instant: the first stamp must survive a repeat given another `now`.
        let second = await Self.repairOutcome(storage, now: ISO8601.date(epochMilliseconds: 1_700_000_001_124))
        #expect((try? second.get()) != nil, "the repeated repair must succeed; got \(second)")
        let afterProbe = try await Self.writeProbe(storage, observer: observer)
        #expect(afterProbe == betweenProbe,
                "a second repair must perform no UPDATE or DDL; \(betweenProbe) became \(afterProbe)")
        #expect(Self.fileBytes(url) == bytesBetween, "a second repair must not write the estate file")
        #expect(try Self.ledgerLines(connection) == ledgerBetween,
                "a second repair with a different instant must keep the first stamp and leave the ledger unchanged")

        observer.close()
        await storage.close()
    }
}
