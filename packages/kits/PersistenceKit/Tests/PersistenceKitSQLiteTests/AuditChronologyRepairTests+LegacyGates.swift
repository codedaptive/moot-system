// AuditChronologyRepairTests+LegacyGates.swift
// AuditChronologyRepairTests: legacy-layout gates, the epoch refusal, ledger, rollbacks and the no-op repair.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    /// S-274 item 5. A supplied `now` whose canonical text is the epoch sentinel is refused before
    /// any mutation, on a damaged legacy estate and on a healthy one. The refusal is the structured
    /// invalidConfiguration with its exact reason, and no row, schema object, ledger line, commit or
    /// file byte changes. The submillisecond instant is nonzero, so only its formatted text refuses it.
    @Test(arguments: AuditChronologyRepairTests.EpochGateCase.all)
    func nowCanonicalEpochRefusesBeforeMutation(_ gate: EpochGateCase) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let storage: SQLiteStorage
        switch gate.estate {
        case .damaged:
            // Missing reason and split columns, packed indexes, and a ledger holding both sentinels.
            try Self.buildPushEstate(at: url, split: [], hasReason: false,
                                     rows: Self.pushRows(SplitLayout(missing: Self.splitColumnNames)),
                                     packedIndexes: Self.packedIndexNames, chronoIndexes: false,
                                     ledger: Self.timestampLedger)
            storage = try SQLiteStorage(configuration: Self.configuration(url))
        case .healthy:
            storage = try SQLiteStorage(configuration: Self.configuration(url))
            try await storage.open(schema: SchemaDeclaration(kitID: "AuditChronologyRepair", version: 1, tables: []))
            let row = UUID()
            for stamp in [
                HLC(physicalTime: 0, logicalCount: 2, nodeID: 1),
                HLC(physicalTime: 1_700_000_000_000_000, logicalCount: Int32.max, nodeID: Int32.max),
            ] {
                try await storage.auditLog.append(Self.auditEvent(row: row, hlc: stamp))
            }
        }
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)
        #expect(ISO8601.string(from: gate.now) == "1970-01-01T00:00:00.000Z",
                "\(gate.name): the instant must format to the epoch sentinel; got \(ISO8601.string(from: gate.now))")

        let schemaBefore = try Self.schemaObjects(connection)
        let rowsBefore = try Self.textRows(connection, Self.auditRowsSQL)
        let ledgerBefore = try Self.ledgerLines(connection)
        let bytesBefore = Self.fileBytes(url)
        let before = try await Self.writeProbe(storage, observer: observer)

        let failure = await Self.repairFailure(storage, now: gate.now)
        #expect((failure as? StorageError) == .invalidConfiguration(
            reason: "audit chronology repair now must not format to the epoch sentinel"),
                "\(gate.name): the epoch instant must refuse with the exact invalidConfiguration; got \(String(describing: failure))")

        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "\(gate.name): a refused repair must not write; \(before) became \(after)")
        #expect(try Self.schemaObjects(connection) == schemaBefore,
                "\(gate.name): a refused repair must not change any schema object")
        #expect(try Self.textRows(connection, Self.auditRowsSQL) == rowsBefore,
                "\(gate.name): a refused repair must not change any row")
        #expect(try Self.ledgerLines(connection) == ledgerBefore,
                "\(gate.name): a refused repair must leave the ledger as it was")
        #expect(Self.fileBytes(url) == bytesBefore,
                "\(gate.name): a refused repair must not write the estate file")

        observer.close()
        await storage.close()
    }

    /// An estate with no migration ledger gets none. The repair still runs its legacy steps,
    /// and it never creates the ledger table or stamps a row into it.
    @Test func push1_absent_ledger_stays_absent() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildPushEstate(at: url, split: [], hasReason: false,
                                 rows: Self.pushRows(SplitLayout(missing: Self.splitColumnNames)),
                                 packedIndexes: Self.packedIndexNames, chronoIndexes: false)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection

        let outcome = await Self.repairOutcome(storage, now: Self.fixedRepairNow)
        #expect((try? outcome.get()) != nil, "a legacy estate without a ledger must repair; got \(outcome)")
        let columns = try Self.auditColumns(connection)
        #expect(columns.contains("physical_time"), "the repair must add the split columns; columns are \(columns)")
        let ledgerTables = try Self.scalarValue(
            connection, "SELECT COUNT(*) FROM sqlite_master WHERE name = '_storagekit_migrations'")
        #expect(ledgerTables == 0, "the repair must not create the migration ledger; \(ledgerTables) exist")

        await storage.close()
    }

    /// A BEFORE UPDATE trigger aborts the audit rewrite or the later ledger rewrite.
    /// Every completed repair step rolls back: added columns, index changes and any audit
    /// row rewrite. The ledger and all schema objects must match their pre-repair state.
    @Test(arguments: AuditChronologyRepairTests.AbortSite.all)
    func push1_failure_rolls_back_all_legacy_steps(_ site: AbortSite) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildPushEstate(at: url, split: [], hasReason: false,
                                 rows: Self.pushRows(SplitLayout(missing: Self.splitColumnNames)),
                                 packedIndexes: Self.packedIndexNames, chronoIndexes: false,
                                 ledger: Self.integerZeroLedger)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)
        try connection.exec("""
            CREATE TRIGGER "pk_push1_forced_abort" BEFORE UPDATE ON "\(site.table)"
            BEGIN SELECT RAISE(ABORT, '\(site.message)'); END
            """)

        let columnsBefore = try Self.auditColumns(connection)
        let indexesBefore = try Self.auditIndexNames(connection)
        let ledgerBefore = try Self.ledgerLines(connection)
        let schemaBefore = try Self.schemaObjects(connection)
        let before = try await Self.writeProbe(storage, observer: observer)

        let failure = await Self.repairFailure(storage, now: Self.fixedRepairNow)
        if case let .backendError(underlying)? = failure as? StorageError {
            #expect(underlying.hasSuffix(": \(site.message)"),
                    "the abort trigger on \(site.table) must propagate after the legacy steps; got \(underlying)")
        } else {
            Issue.record("the abort trigger must propagate backendError; got \(String(describing: failure))")
        }

        #expect(try Self.auditColumns(connection) == columnsBefore,
                "the added columns must roll back to \(columnsBefore)")
        #expect(try Self.auditIndexNames(connection) == indexesBefore,
                "the dropped packed indexes must roll back")
        #expect(try Self.ledgerLines(connection) == ledgerBefore, "the ledger rewrite must roll back")
        let schemaAfter = try Self.schemaObjects(connection)
        #expect(schemaAfter == schemaBefore, "every schema object must roll back; got \(schemaAfter)")
        // total_changes still counts row changes that were rolled back, so the committed
        // state (data_version and schema_version) is what proves nothing was kept.
        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after.dataVersion == before.dataVersion && after.schemaVersion == before.schemaVersion,
                "a rolled-back repair must commit nothing; \(before) became \(after)")

        observer.close()
        await storage.close()
    }

    /// Inside a caller's transaction the repair takes a savepoint and never commits. The
    /// caller's own earlier write and every legacy step must be undone when the caller rolls back.
    @Test func push1_outer_rollback_restores_all_legacy_steps() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        try Self.buildPushEstate(at: url, split: [], hasReason: false,
                                 rows: Self.pushRows(SplitLayout(missing: Self.splitColumnNames)),
                                 packedIndexes: Self.packedIndexNames, chronoIndexes: false,
                                 ledger: Self.integerZeroLedger)
        let storage = try SQLiteStorage(configuration: Self.configuration(url))
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)

        let columnsBefore = try Self.auditColumns(connection)
        let indexesBefore = try Self.auditIndexNames(connection)
        let ledgerBefore = try Self.ledgerLines(connection)
        let before = try await Self.writeProbe(storage, observer: observer)

        await #expect(throws: PushOuterRollback.self) {
            try await storage.transaction { _ in
                try connection.exec("""
                    INSERT INTO "_storagekit_migrations" ("kit_id", "version", "applied_at")
                    VALUES ('outer_write', 9, '2026-01-02T00:00:00.000Z')
                    """)
                let outcome = await Self.repairOutcome(storage, now: Self.fixedRepairNow)
                #expect((try? outcome.get()) != nil,
                        "the repair inside a caller transaction must succeed; got \(outcome)")
                let inside = try await Self.writeProbe(storage, observer: observer)
                #expect(inside.dataVersion == before.dataVersion && inside.schemaVersion == before.schemaVersion,
                        "the repair must not commit the caller's transaction; \(before) became \(inside)")
                throw PushOuterRollback()
            }
        }

        #expect(try Self.auditColumns(connection) == columnsBefore,
                "the caller's rollback must undo the added columns")
        #expect(try Self.auditIndexNames(connection) == indexesBefore,
                "the caller's rollback must undo the dropped packed indexes")
        #expect(try Self.ledgerLines(connection) == ledgerBefore,
                "the caller's rollback must undo the ledger rewrite and the earlier outer write")
        // The caller's own insert and the repair's rewrites are rolled back, but total_changes
        // still counts them, so only the committed state is compared.
        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after.dataVersion == before.dataVersion && after.schemaVersion == before.schemaVersion,
                "a rolled-back caller must leave no commit behind; \(before) became \(after)")

        observer.close()
        await storage.close()
    }

    /// A repair that finds nothing to do writes nothing and emits no TableChange. A legacy
    /// estate is repaired once first, and the second call is then checked. A healthy estate
    /// written by the ordinary open path is checked directly, as a preservation guard. The
    /// emitted would arrive ahead of the marker and fail the check.
    @Test(arguments: AuditChronologyRepairTests.PushEstateKind.allCases)
    func push1_repeat_and_healthy_write_nothing(_ kind: PushEstateKind) async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let storage: SQLiteStorage
        switch kind {
        case .legacy:
            try Self.buildPushEstate(at: url, split: Self.splitColumnNames, hasReason: false,
                                     rows: Self.pushRows(SplitLayout(missing: [])),
                                     packedIndexes: Self.packedIndexNames, chronoIndexes: true,
                                     ledger: Self.integerZeroLedger)
            storage = try SQLiteStorage(configuration: Self.configuration(url))
        case .healthy:
            storage = try SQLiteStorage(configuration: Self.configuration(url))
            try await storage.open(schema: SchemaDeclaration(kitID: "AuditChronologyRepair", version: 1, tables: []))
            let row = UUID()
            let stamps = [
                HLC(physicalTime: 1_700_000_000_000_000, logicalCount: Int32.max, nodeID: Int32.max),
                HLC(physicalTime: 0, logicalCount: 2, nodeID: 1),
                HLC(physicalTime: 0, logicalCount: 0, nodeID: 0),
            ]
            for stamp in stamps {
                try await storage.auditLog.append(Self.auditEvent(row: row, hlc: stamp))
            }
        }
        let connection = await storage.backend.connection
        let observer = try SQLiteConnection(url: url, busyTimeout: 5)
        let observers = await storage.backend.observerRegistry
        let registry = try #require(observers, "the storage has no observer registry")
        var changes = registry.registerAllTables().makeAsyncIterator()
        // read before the marker was emitted by the call since the last check.
        func emittedSinceLastCheck() async -> [String] {
            let marker = UUID()
            registry.notify(TableChange(table: "_storagekit_audit", event: .update, rowKey: marker))
            var emitted: [String] = []
            while let change = await changes.next() {
                if change.rowKey == marker { break }
                emitted.append("\(change.event) on \(change.table)")
            }
            return emitted
        }

        if kind == .legacy {
            let first = await Self.repairOutcome(storage, now: Self.fixedRepairNow)
            #expect((try? first.get()) != nil, "the legacy estate must repair; got \(first)")
            let columns = try Self.auditColumns(connection)
            #expect(columns.contains("reason") && columns.contains("physical_time"),
                    "the first repair must add the reason and split columns; columns are \(columns)")
            let firstEmitted = await emittedSinceLastCheck()
            #expect(firstEmitted.isEmpty, "the first legacy repair must emit no TableChange; got \(firstEmitted)")
        }

        let before = try await Self.writeProbe(storage, observer: observer)
        let bytesBefore = Self.fileBytes(url)
        let eventsBefore = try Self.scalarValue(connection, "SELECT COUNT(*) FROM \"_storagekit_audit\"")

        let outcome = await Self.repairOutcome(storage, now: Self.fixedRepairNow)
        let report = try? outcome.get()
        #expect(report?.rowsRepaired == 0 && report?.rebuiltIndexes.isEmpty == true,
                "\(kind): a repair that finds nothing to do reports nothing; got \(outcome)")
        let noOpEmitted = await emittedSinceLastCheck()
        #expect(noOpEmitted.isEmpty, "\(kind): a no-op repair must emit no TableChange; got \(noOpEmitted)")
        let after = try await Self.writeProbe(storage, observer: observer)
        #expect(after == before, "\(kind): a no-op repair must write no row and no schema; \(before) became \(after)")
        #expect(Self.fileBytes(url) == bytesBefore, "\(kind): a no-op repair must not write the estate file")
        let eventsAfter = try Self.scalarValue(connection, "SELECT COUNT(*) FROM \"_storagekit_audit\"")
        #expect(eventsAfter == eventsBefore, "\(kind): a no-op repair must add no audit event; \(eventsBefore) became \(eventsAfter)")

        observer.close()
        await storage.close()
    }
}
