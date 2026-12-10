// MigrateFailureDeclarationsTests.swift
//
// A migrate that is refused leaves the table declarations the registry holds, the
// kit's stored version and the table list as they were. A migrate whose first
// pending hop fails leaves the same, and the tables it declared for the first time
// are gone with that hop: SQLite creates a declared table inside the first pending
// hop's transaction, not before the ladder (S-88). A migrate whose later hop fails
// leaves the registry matching the layout the committed hops wrote, and the stored
// version at the last committed hop (S-89). The cases on SQLite:
//
//   V1 a ladder hole (no hop starts at the stored version), outside a transaction
//   V2 a hop that fails after its first operation, outside a transaction
//   V3 V1 inside a transaction that catches the refusal and commits
//   V4 V2 inside a transaction that catches the failure and commits
//   T1 (S-88) a first hop that fails after its first operation, outside a
//      transaction: the table the migrate declares for the first time is gone
//   T1c T1 inside a transaction that catches the failure and commits
//   T2 (S-89) a later hop fails after an earlier hop committed, outside a transaction
//   T2c T2 inside a transaction that catches the failure and commits
//   D1 (K-641) another kit's committed hop drops the owner's table, then a later hop
//      fails: the registry keeps the table's declaration and owner. The DROP is not
//      owner-checked; raw recreation without registration then checks typed decoding
//   D2 (K-641) another kit opens with a historical DropTable of the table and no pending
//      hop: the table stays on disk, typed, and owned by the kit that declared it
//   D3 (K-641) control: the owner's own committed DropTable removes its declaration and
//      owner, so a later kit's declaration of the table is accepted
//   R1 (K-642) the owner's ladder drops the table and declares it again in a later hop:
//      after success it is registered to the owner at the new layout, and a typed read decodes
//   R1c (K-642) R1 followed by a failing hop: the committed view is kept
//   P1 (K-674) the owner's replayLadder drops `notes` and declares nothing: the table
//      and the registry's declaration and owner for it are gone
//   P2 (K-674) another kit's replayLadder drops `notes` without declaring it: the
//      owner's declaration and owner stay registered, and a typed read decodes
//   P3 (K-674) the owner's replayLadder drops `notes` and declares it again: the owner
//      keeps the declaration, and a typed read decodes
//   P4 (K-674) a replayLadder whose second hop fails after dropping `notes`: the table,
//      its row and the registry are unchanged, at top level and caught inside a
//      transaction that commits (P4c)
//   P5 (K-674) the owner's replayLadder drops `notes` inside a transaction and succeeds:
//      the registry prunes it inside that transaction, and the rollback restores the row,
//      the layout and the owner
//
// V5 (K-569) is a second task that registers a table while the first task's
// transaction is open. The first transaction then rolls back, and the second
// task's registration must survive.
//
// The registry is private to the storage, so the tests read it through the
// migrate path that checks it. A kit other than the owner that declares
// `records` is accepted only when its layout matches the registered one, and a
// refusal names the owner. expectRegistryHoldsBaseLayout probes both directions:
// the base layout must be accepted and the changed layout must be refused. A
// registry that still holds the changed layout fails both probes.
// expectCommittedRegistry applies the same probes to the layouts T2 and T2c leave
// registered.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

// The V5 interleaving waits on a second task. A registration that never returns
// would hang the run, so the suite is bounded.
@Suite("Migrate failure leaves declarations (SQLite)", .persistenceScratchDirectory, .timeLimit(.minutes(1)))
struct MigrateFailureDeclarationsSQLiteTests {

    // MARK: - V1 and V2: outside a transaction

    /// V1. A migrate from stored version 1 to 3 has no hop from 1, so it is
    /// refused before any user table is created. The registry, the table list and
    /// the stored version are as they were before the call.
    @Test func sqliteLadderHoleOutsideTransactionLeavesDeclarations() async throws {
        let url = PersistenceScratchDirectory.url("migrate-hole.sqlite")
        let storage = try makeStorage(url)
        try await storage.migrate(to: Self.baseLayout())
        let tablesBefore = try rawNames(at: url, Self.tableList)
        let columnsBefore = try rawNames(at: url, Self.recordsColumns)

        do {
            try await storage.migrate(to: Self.holeLayout())
            Issue.record("a migrate with no hop from the stored version must be refused")
        } catch StorageError.migrationFailed(let version, _) {
            #expect(version == 1, "the refusal must name the stored version 1")
        } catch {
            Issue.record("expected the ladder-hole refusal, got \(error)")
        }
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 1)
        await expectRegistryHoldsBaseLayout(storage)
        await storage.close()

        let tablesAfter = try rawNames(at: url, Self.tableList)
        let columnsAfter = try rawNames(at: url, Self.recordsColumns)
        #expect(tablesAfter == tablesBefore, "the refused migrate must create no table")
        #expect(columnsAfter == columnsBefore, "the refused migrate must leave records' columns alone")
    }

    /// V2. A hop whose second statement fails is undone whole, and the registry
    /// must not keep the layout the failed hop was declaring for `records`.
    @Test func sqliteFailedHopOutsideTransactionLeavesDeclarations() async throws {
        let url = PersistenceScratchDirectory.url("migrate-failed-hop.sqlite")
        let storage = try makeStorage(url)
        try await storage.migrate(to: Self.baseLayout())
        let tablesBefore = try rawNames(at: url, Self.tableList)
        let columnsBefore = try rawNames(at: url, Self.recordsColumns)

        do {
            try await storage.migrate(to: Self.failingLayout())
            Issue.record("a hop whose second statement fails must throw")
        } catch StorageError.migrationFailed {
        } catch {
            Issue.record("expected migrationFailed from the failed hop, got \(error)")
        }
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 1)
        await expectRegistryHoldsBaseLayout(storage)
        await storage.close()

        let tablesAfter = try rawNames(at: url, Self.tableList)
        let columnsAfter = try rawNames(at: url, Self.recordsColumns)
        #expect(tablesAfter == tablesBefore, "the failed hop must create no table")
        #expect(columnsAfter == columnsBefore, "the failed hop must leave no column behind")
    }

    // MARK: - V3 and V4: caught inside a transaction that commits

    /// V3. The same refusal as V1, caught inside a transaction that then
    /// commits. The commit must not carry any declaration the refused migrate
    /// would have written.
    @Test func sqliteLadderHoleCaughtThenCommittedLeavesDeclarations() async throws {
        let url = PersistenceScratchDirectory.url("migrate-hole-committed.sqlite")
        let storage = try makeStorage(url)
        try await storage.migrate(to: Self.baseLayout())
        let tablesBefore = try rawNames(at: url, Self.tableList)
        let columnsBefore = try rawNames(at: url, Self.recordsColumns)

        try await storage.transaction { _ in
            do {
                try await storage.migrate(to: Self.holeLayout())
                Issue.record("a migrate with no hop from the stored version must be refused")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 1, "the refusal must name the stored version 1")
            } catch {
                Issue.record("expected the ladder-hole refusal, got \(error)")
            }
        }
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 1)
        await expectRegistryHoldsBaseLayout(storage)
        await storage.close()

        let tablesAfter = try rawNames(at: url, Self.tableList)
        let columnsAfter = try rawNames(at: url, Self.recordsColumns)
        #expect(tablesAfter == tablesBefore, "the committed transaction must create no table")
        #expect(columnsAfter == columnsBefore, "the committed transaction must leave records' columns alone")
    }

    /// V4. The failed hop of V2, caught inside a transaction that then commits.
    /// The hop's layout must not survive the commit.
    @Test func sqliteFailedHopCaughtThenCommittedLeavesDeclarations() async throws {
        let url = PersistenceScratchDirectory.url("migrate-failed-hop-committed.sqlite")
        let storage = try makeStorage(url)
        try await storage.migrate(to: Self.baseLayout())
        let tablesBefore = try rawNames(at: url, Self.tableList)
        let columnsBefore = try rawNames(at: url, Self.recordsColumns)

        try await storage.transaction { _ in
            do {
                try await storage.migrate(to: Self.failingLayout())
                Issue.record("a hop whose second statement fails must throw")
            } catch StorageError.migrationFailed {
            } catch {
                Issue.record("expected migrationFailed from the failed hop, got \(error)")
            }
        }
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 1)
        await expectRegistryHoldsBaseLayout(storage)
        await storage.close()

        let tablesAfter = try rawNames(at: url, Self.tableList)
        let columnsAfter = try rawNames(at: url, Self.recordsColumns)
        #expect(tablesAfter == tablesBefore, "the committed transaction must create no table")
        #expect(columnsAfter == columnsBefore, "the committed transaction must leave no column behind")
    }

    // MARK: - T1 and T1c: a failed first hop takes the tables it declared (S-88)

    /// T1 (S-88). The first pending hop fails at its second operation. `side_table`
    /// is declared for the first time by this migrate, and SQLite creates it inside
    /// the hop's transaction, so the rollback takes it. The stored version stays at
    /// 1, `side_table` cannot be written, and the registry holds the base layout.
    @Test func sqliteFailedFirstHopOutsideTransactionDropsNewTable() async throws {
        let url = PersistenceScratchDirectory.url("failed-first-hop.sqlite")
        let storage = try makeStorage(url)
        try await storage.migrate(to: Self.baseLayout())
        _ = try await seedRecord(storage)
        let tablesBefore = try rawNames(at: url, Self.tableList)
        let columnsBefore = try rawNames(at: url, Self.recordsColumns)

        do {
            try await storage.migrate(to: Self.firstHopFailingLayout())
            Issue.record("a first hop whose second operation fails must throw")
        } catch StorageError.migrationFailed(let version, _) {
            #expect(version == 2, "the failed hop is the 1 to 2 hop, so the error names version 2 (\(version))")
        } catch {
            Issue.record("expected migrationFailed from the failed first hop, got \(error)")
        }
        try await expectFirstHopFailureKeptDeclarations(storage)
        await storage.close()

        let tablesAfter = try rawNames(at: url, Self.tableList)
        let columnsAfter = try rawNames(at: url, Self.recordsColumns)
        #expect(tablesAfter == tablesBefore, "the failed first hop must leave no new table (have \(tablesAfter))")
        #expect(columnsAfter == columnsBefore, "the failed first hop must leave records' columns alone")
    }

    /// T1c (S-88). T1 caught inside a transaction that then commits. The migrate
    /// ran inside the owner's transaction, so its hop is a SAVEPOINT the failure
    /// rolls back, and the commit must not carry `side_table`.
    @Test func sqliteFailedFirstHopCaughtThenCommittedDropsNewTable() async throws {
        let url = PersistenceScratchDirectory.url("failed-first-hop-committed.sqlite")
        let storage = try makeStorage(url)
        try await storage.migrate(to: Self.baseLayout())
        _ = try await seedRecord(storage)
        let tablesBefore = try rawNames(at: url, Self.tableList)
        let columnsBefore = try rawNames(at: url, Self.recordsColumns)

        try await storage.transaction { _ in
            do {
                try await storage.migrate(to: Self.firstHopFailingLayout())
                Issue.record("a first hop whose second operation fails must throw")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 2, "the failed hop is the 1 to 2 hop, so the error names version 2 (\(version))")
            } catch {
                Issue.record("expected migrationFailed from the failed first hop, got \(error)")
            }
        }
        try await expectFirstHopFailureKeptDeclarations(storage)
        await storage.close()

        let tablesAfter = try rawNames(at: url, Self.tableList)
        let columnsAfter = try rawNames(at: url, Self.recordsColumns)
        #expect(tablesAfter == tablesBefore, "the committed transaction must leave no new table (have \(tablesAfter))")
        #expect(columnsAfter == columnsBefore, "the committed transaction must leave records' columns alone")
    }
}
