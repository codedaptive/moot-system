// MigrateFailureDeclarationsTests+Replay.swift
// MigrateFailureDeclarationsSQLiteTests: P1 to P5, replayLadder prunes what its own DropTable removes (K-674).

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    // MARK: - P1 to P5: replayLadder prunes what its own DropTable removes (K-674)

    /// P1 (K-674). The owner's replay drops `notes` and declares nothing. The table is
    /// gone from disk, and the registry holds no declaration or owner for it.
    @Test func sqliteReplayDropOfOwnTableRemovesDeclarationAndOwner() async throws {
        let url = PersistenceScratchDirectory.url("replay-own-drop.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: Self.notesOpenLayout())
        let before = try rawNames(at: url, Self.tableList)
        #expect(before.contains("notes"), "notes must exist before the replay (have \(before))")

        try await storage.replayLadder(schema: Self.notesDropLayout(kitID: Self.notesOwnerID), fromVersion: 1)
        let after = try rawNames(at: url, Self.tableList)
        #expect(!after.contains("notes"), "the replayed DROP must remove notes (have \(after))")
        await expectNotesUnregistered(storage)
        await storage.close()
    }

    /// P2 (K-674). The owner declares `notes`, and another kit's replay drops it without
    /// declaring it. That DROP is not owner-checked, so the table leaves the disk, but
    /// the registry keeps the owner's declaration and owner. A raw recreation without a
    /// declaration then reads typed through that surviving registration.
    /// Known divergence (BUG K-673): settled S-69 requires refusal of another kit's DROP.
    /// This control intentionally pins the temporary current successful-drop behavior,
    /// not the approved contract. Refusal implementation is held in `pk-declaration-merge-rule`.
    @Test func sqliteReplayDropByOtherKitKeepsOwnerDeclaration() async throws {
        let url = PersistenceScratchDirectory.url("replay-foreign-drop.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: Self.notesOpenLayout())
        try await storage.replayLadder(schema: Self.notesDropLayout(kitID: Self.notesDropKitID), fromVersion: 1)
        let tables = try rawNames(at: url, Self.tableList)
        #expect(!tables.contains("notes"), "the other kit's replayed DROP must remove notes from disk (have \(tables))")

        // Recreate only the physical table, so the typed read tests the owner's registration.
        let id = UUID()
        try rawExecute(at: url, """
            CREATE TABLE notes (id TEXT NOT NULL PRIMARY KEY, body TEXT NOT NULL);
            INSERT INTO notes (id, body) VALUES ('\(id.uuidString)', 'seed');
            """)
        try await expectNotesKept(storage, seeded: id, at: url)
        await storage.close()
    }

    /// P3 (K-674). The owner's replay drops `notes` and declares it again at the same
    /// layout. The name is re-declared by the owner, so the registry keeps the owner's
    /// declaration, and a typed read through the re-created table succeeds.
    @Test func sqliteReplayRedeclaredTableIsRegisteredToOwner() async throws {
        let url = PersistenceScratchDirectory.url("replay-redeclared.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: Self.notesOpenLayout())

        try await storage.replayLadder(schema: Self.notesRedeclaredLayout(), fromVersion: 1)
        let columns = try rawNames(at: url, Self.notesColumns)
        #expect(columns == ["id", "body"], "notes must be on disk at its layout after the re-declaration (have \(columns))")
        let id = UUID()
        _ = try await storage.rowStore.insert(table: "notes", values: [
            "id": .uuid(id), "body": .text("n"),
        ])
        let rows = try await storage.rowStore.query(table: "notes")
        #expect(rows.first?["id"] == .uuid(id), "notes.id must read back as a typed UUID after the re-declaration")
        await expectNotesOwned(by: Self.notesOwnerID, storage)
        await storage.close()
    }

    /// P4 (K-674). The owner's replay drops `notes` in hop 1 to 2, and hop 2 to 3 fails.
    /// The replay is one transaction, so the drop is undone, the table keeps its row, and
    /// the registry is unchanged: nothing is pruned before the replay succeeds.
    @Test func sqliteReplayDropThenFailureKeepsTableAndOwner() async throws {
        let url = PersistenceScratchDirectory.url("replay-drop-then-failure.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: Self.notesOpenLayout())
        let id = try await seedNote(storage)

        do {
            try await storage.replayLadder(schema: Self.notesFailingDropLayout(), fromVersion: 1)
            Issue.record("a replay whose second hop fails must throw")
        } catch StorageError.migrationFailed(let version, _) {
            #expect(version == 3, "the replay error reports the target schema version 3, regardless of which hop fails (\(version))")
        } catch {
            Issue.record("expected migrationFailed from the failed replay, got \(error)")
        }
        try await expectNotesKept(storage, seeded: id, at: url)
        await storage.close()
    }

    /// P4c (K-674). P4 caught inside a transaction that then commits. The failed replay
    /// rolls back to its SAVEPOINT, so the commit must keep the table, its row and the
    /// registry entry.
    @Test func sqliteReplayDropThenFailureCaughtThenCommittedKeepsTableAndOwner() async throws {
        let url = PersistenceScratchDirectory.url("replay-drop-then-failure-committed.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: Self.notesOpenLayout())
        let id = try await seedNote(storage)

        try await storage.transaction { _ in
            do {
                try await storage.replayLadder(schema: Self.notesFailingDropLayout(), fromVersion: 1)
                Issue.record("a replay whose second hop fails must throw")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 3, "the replay error reports the target schema version 3, regardless of which hop fails (\(version))")
            } catch {
                Issue.record("expected migrationFailed from the failed replay, got \(error)")
            }
        }
        try await expectNotesKept(storage, seeded: id, at: url)
        await storage.close()
    }

    /// P5 (K-674). The owner's replay drops `notes` inside its own transaction and
    /// succeeds. The registry must be pruned while that transaction is open, and the
    /// rollback that follows must restore the row, the layout and the owner.
    @Test func sqliteReplayOwnDropPrunesInsideTransactionAndRollbackRestores() async throws {
        let url = PersistenceScratchDirectory.url("replay-own-drop-rolled-back.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: Self.notesOpenLayout())
        let id = try await seedNote(storage)

        await #expect(throws: Rollback.self) {
            try await storage.transaction { _ in
                try await storage.replayLadder(schema: Self.notesDropLayout(kitID: Self.notesOwnerID), fromVersion: 1)
                // The replay has succeeded inside this transaction, so no notes entry is left.
                await expectNotesUnregistered(storage)
                throw Rollback()
            }
        }
        try await expectNotesKept(storage, seeded: id, at: url)
        await storage.close()
    }
}
