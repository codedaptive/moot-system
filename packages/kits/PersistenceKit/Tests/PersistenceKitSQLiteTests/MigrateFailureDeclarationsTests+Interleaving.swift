// MigrateFailureDeclarationsTests+Interleaving.swift
// MigrateFailureDeclarationsSQLiteTests: V5, a rollback must not undo another task's registration (K-569).

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    // MARK: - V5: a rollback must not undo another task's registration (K-569)

    /// V5. Task A's transaction migrates the owner to version 2, which registers
    /// the changed `records` layout and logs the layout it replaces. While A is
    /// still open, task B calls openExisting for the same kit with its own layout
    /// for `records`. openExisting is not gated, so B runs while A's block is
    /// suspended. A then rolls back. The rollback must not put back the layout A
    /// replaced over B's registration, so B's layout must still be registered.
    @Test func sqliteOpenExistingSurvivesOtherTransactionRollback() async throws {
        let url = PersistenceScratchDirectory.url("open-existing-rollback.sqlite")
        let storage = try makeStorage(url)
        try await storage.migrate(to: Self.baseLayout())

        // `migrated` tells B that A has registered its layout. `openedOther` tells
        // A that B has finished. B finishes `openedOther` on every exit, so A
        // cannot wait forever on a B that threw.
        let (migrated, migratedSignal) = AsyncStream<Void>.makeStream()
        let (openedOther, openedOtherSignal) = AsyncStream<Void>.makeStream()
        let other = Task {
            defer { openedOtherSignal.finish() }
            for await _ in migrated { break }
            try await storage.openExisting(schema: Self.reopenedLayout())
        }
        await #expect(throws: Rollback.self) {
            try await storage.transaction { _ in
                // Finish on every exit, so B never waits on a block that threw early.
                defer { migratedSignal.finish() }
                try await storage.migrate(to: Self.succeedingLayout())
                migratedSignal.yield(())
                for await _ in openedOther { break }
                throw Rollback()
            }
        }
        try await other.value
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 1,
                "the ledger row must roll back with the transaction")

        // The registry must hold the layout B wrote. A kit declaring that layout is
        // accepted (the positive check). A kit declaring the base layout is refused
        // and the refusal names the owner (the negative check): the base layout is
        // what the unconditional restore puts back. openSchema creates user tables
        // with CREATE TABLE IF NOT EXISTS, so the accepted probe runs no DDL that
        // conflicts with the table as the rollback left it.
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: "MigrateProbe", version: 1, tables: [Self.reopenedRecords]))
        } catch {
            Issue.record("the layout B registered must survive A's rollback, so a kit declaring it must be accepted; got \(error)")
        }
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: "MigrateProbe", version: 1, tables: [Self.baseRecords]))
            Issue.record("the base layout must be refused: the registry must not hold it after A's rollback")
        } catch StorageError.constraintViolation(let detail) {
            #expect(detail.contains("from MigrateOwner and MigrateProbe"),
                    "the refusal must name MigrateOwner as the owner (\(detail))")
        } catch {
            Issue.record("expected a constraintViolation from the base-layout probe, got \(error)")
        }
        await storage.close()
    }
}
