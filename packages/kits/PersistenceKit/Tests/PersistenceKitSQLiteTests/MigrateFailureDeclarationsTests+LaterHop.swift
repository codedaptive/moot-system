// MigrateFailureDeclarationsTests+LaterHop.swift
// MigrateFailureDeclarationsSQLiteTests: T2 and T2c, a later hop's failure keeps the committed layout (S-89).

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    // MARK: - T2 and T2c: a later hop's failure keeps the committed layout (S-89)

    /// T2 (S-89). Hop 1 to 2 commits, then hop 2 to 3 fails. The stored version is 2,
    /// the committed `ref_id` takes and returns typed UUIDs, the failed hop's columns
    /// are absent, and the registry holds the layouts the committed hops wrote.
    @Test func sqliteLaterHopFailureOutsideTransactionKeepsCommittedLayout() async throws {
        let url = PersistenceScratchDirectory.url("later-hop-failure.sqlite")
        let storage = try makeStorage(url)
        try await storage.migrate(to: Self.baseLayout())
        let seeded = try await seedRecord(storage)

        do {
            try await storage.migrate(to: Self.laterHopFailingLayout())
            Issue.record("a later hop whose second operation fails must throw")
        } catch StorageError.migrationFailed(let version, _) {
            #expect(version == 3, "the failed hop is the 2 to 3 hop, so the error names version 3 (\(version))")
        } catch {
            Issue.record("expected migrationFailed from the later hop, got \(error)")
        }
        try await expectCommittedHopKept(storage, seeded: seeded)
        await storage.close()
    }

    /// T2c (S-89). T2 caught inside a transaction that then commits. The committed
    /// hop's SAVEPOINT is released into the owner's transaction, and the failed hop's
    /// SAVEPOINT is rolled back; the commit must keep the committed layout.
    @Test func sqliteLaterHopFailureCaughtThenCommittedKeepsCommittedLayout() async throws {
        let url = PersistenceScratchDirectory.url("later-hop-failure-committed.sqlite")
        let storage = try makeStorage(url)
        try await storage.migrate(to: Self.baseLayout())
        let seeded = try await seedRecord(storage)

        try await storage.transaction { _ in
            do {
                try await storage.migrate(to: Self.laterHopFailingLayout())
                Issue.record("a later hop whose second operation fails must throw")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 3, "the failed hop is the 2 to 3 hop, so the error names version 3 (\(version))")
            } catch {
                Issue.record("expected migrationFailed from the later hop, got \(error)")
            }
        }
        try await expectCommittedHopKept(storage, seeded: seeded)
        await storage.close()
    }

    /// R-260: a fresh instance has no registry, but CREATE IF NOT EXISTS does not
    /// replace the v1 table on disk. InMemory has no on-disk state across instances,
    /// so there is no InMemory twin of this reopened-estate vector.
    @Test func sqliteLaterHopFailureOnReopenedEstateKeepsCommittedLayout() async throws {
        let url = PersistenceScratchDirectory.url("later-hop-reopened.sqlite")
        let first = try makeStorage(url)
        try await first.open(schema: Self.baseLayout())
        let seeded = try await seedRecord(first)
        await first.close()

        let reopened = try makeStorage(url)
        do {
            do {
                try await reopened.open(schema: Self.laterHopFailingLayout())
                Issue.record("the 2 to 3 hop must fail on the reopened estate")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 3)
            }
            let rows = try await reopened.rowStore.query(table: "records")
            #expect(rows.count == 1)
            #expect(rows.first?["id"] == .uuid(seeded))
            #expect(rows.first?["name"] == .text("seed"))
            #expect(rows.first?["score"] == nil)
            #expect(rows.first?["tag"] == nil)
            try await expectCommittedHopKept(reopened, seeded: seeded)
            #expect(try rawNames(at: url, Self.recordsColumns) == ["id", "name", "ref_id"])
        } catch {
            await reopened.close()
            throw error
        }
        await reopened.close()
    }

    /// A committed DropTable hop prunes its declaration and owner inside the
    /// outer transaction. Rolling that transaction back must restore both. The
    /// incompatible probe is accepted only if the dropped entry really is gone.
    @Test func sqliteRolledBackDropTableRestoresPrunedTableAndOwner() async throws {
        let url = PersistenceScratchDirectory.url("rolled-back-drop.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: SchemaDeclaration(
            kitID: Self.kitID, version: 1, tables: [Self.baseRecords, Self.sideTable]))
        await expectRegistryHoldsBaseLayout(storage)
        await #expect(throws: Rollback.self) {
            try await storage.transaction { _ in
                try await storage.migrate(to: SchemaDeclaration(
                    kitID: Self.kitID, version: 2, tables: [Self.sideTable],
                    migrations: [Migration(fromVersion: 1, toVersion: 2,
                        operations: [.dropTable(name: "records")])]))
                #expect(try rawNames(at: url, Self.tableList).contains("side_table"))
                do {
                    try await storage.migrate(to: SchemaDeclaration(
                        kitID: "DropProbe", version: 1, tables: [Self.changedRecords]))
                } catch {
                    Issue.record("the committed DropTable must prune records and its owner before rollback; got \(error)")
                }
                throw Rollback()
            }
        }
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 1)
        #expect(try rawNames(at: url, Self.recordsColumns) == ["id", "name"])
        await expectRegistryHoldsBaseLayout(storage)
        await storage.close()
    }
}
