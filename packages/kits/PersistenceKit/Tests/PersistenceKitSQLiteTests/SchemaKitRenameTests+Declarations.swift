// SchemaKitRenameTests+Declarations.swift
// SchemaKitRenameTests: declarations a migrate replaces inside a transaction (ruling S-50).

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import Testing
import PersistenceKitTestSupport

extension SchemaKitRenameTests {

    // MARK: - Declarations (ruling S-50)

    /// A rolled-back migrate puts back the declaration it replaced. After the
    /// rollback the base layout is the registered declaration: the typed read
    /// and the snapshot show the base columns, a kit declaring the base layout
    /// matches it, and a kit declaring the rolled-back layout is refused. The
    /// owner's later migrate then runs as if the rolled-back one never happened.
    ///
    /// The base-layout drawer is deleted before that migrate, so the typed read
    /// after it sees only the row that carries `ref_id`.
    @Test func rolledBackMigrateLeavesOldDeclarations() async throws {
        let storage = try makeStorage()
        try await storage.migrate(to: Self.baseLayout(kitID: "OldKit"))

        await #expect(throws: RenameRollback.self) {
            try await storage.transaction { _ in
                try await storage.migrate(to: Self.changedLayout(kitID: "OldKit", version: 2))
                throw RenameRollback()
            }
        }
        #expect(try await storage.currentSchemaVersion(for: "OldKit") == 1,
                "the ledger row must roll back with the transaction")

        try await seedBaseDrawer(storage)
        try await expectBaseShape(storage)

        do {
            try await storage.migrate(to: Self.baseLayout(kitID: "OtherKit"))
        } catch {
            Issue.record("a kit declaring the base layout must match the restored declaration, got \(error)")
        }
        await expectNotOwner(storage, kitID: "NewKit", version: 2)

        _ = try await storage.rowStore.delete(table: "drawers", where: .isTrue)
        try await storage.migrate(to: Self.changedLayout(kitID: "OldKit", version: 2))
        #expect(try await storage.currentSchemaVersion(for: "OldKit") == 2)
        let refID = UUID()
        try await seedDrawer(storage, refID: refID)
        try await expectRefIDShape(storage, refID: refID)
        await storage.close()
    }

    /// A rename, a migrate under the new id and a rollback of the whole block
    /// leave the old layout under the old id. The rename's ownership move is
    /// undone (S-23), and the declaration the migrate replaced is put back
    /// (S-50), so the new id is not the owner and its changed layout is refused.
    @Test func renameThenMigrateUnderNewIdThenRollbackLeavesOldLayoutUnderOldId() async throws {
        let storage = try makeStorage()
        try await storage.migrate(to: Self.baseLayout(kitID: "OldKit"))

        await #expect(throws: RenameRollback.self) {
            try await storage.transaction { _ in
                let outcome = try await storage.renameSchemaKit(from: "OldKit", to: "NewKit")
                #expect(outcome == .renamed(version: 1))
                try await storage.migrate(to: Self.changedLayout(kitID: "NewKit", version: 2))
                throw RenameRollback()
            }
        }
        #expect(try await storage.currentSchemaVersion(for: "OldKit") == 1,
                "the ledger row must roll back with the transaction")
        #expect(try await storage.currentSchemaVersion(for: "NewKit") == 0,
                "no ledger row may exist under the new id after the rollback")

        try await seedBaseDrawer(storage)
        try await expectBaseShape(storage)
        await expectNotOwner(storage, kitID: "NewKit", version: 2)
        await storage.close()
    }

    /// A committed migrate keeps the declarations it wrote. The changed layout
    /// is what the typed read and the snapshot show, and a kit declaring the
    /// replaced base layout is refused.
    ///
    /// The restore on rollback must leave the declarations of a committed
    /// migrate alone.
    @Test func committedMigrateKeepsNewDeclarations() async throws {
        let storage = try makeStorage()
        try await storage.migrate(to: Self.baseLayout(kitID: "OldKit"))

        try await storage.transaction { _ in
            try await storage.migrate(to: Self.changedLayout(kitID: "OldKit", version: 2))
        }
        #expect(try await storage.currentSchemaVersion(for: "OldKit") == 2)

        let refID = UUID()
        try await seedDrawer(storage, refID: refID)
        try await expectRefIDShape(storage, refID: refID)

        do {
            try await storage.migrate(to: Self.baseLayout(kitID: "OtherKit"))
            Issue.record("the committed changed layout must refuse a kit declaring the base layout")
        } catch StorageError.constraintViolation(let detail) {
            #expect(detail.contains("conflicting declarations"),
                    "the refusal must name the conflicting declarations (\(detail))")
            #expect(detail.contains("drawers"), "the refusal must name drawers (\(detail))")
        } catch {
            Issue.record("expected a constraintViolation for OtherKit, got \(error)")
        }
        await storage.close()
    }

    /// A rolled-back migrate that adds a table, with an index on it, leaves the
    /// table unregistered: a different kit may then declare `extra` with its own
    /// layout.
    @Test func rolledBackMigrateThatAddsATableLeavesItUnregistered() async throws {
        let storage = try makeStorage()
        try await storage.migrate(to: Self.baseLayout(kitID: "OldKit"))

        await #expect(throws: RenameRollback.self) {
            try await storage.transaction { _ in
                try await storage.migrate(to: Self.addedTableLayout(kitID: "OldKit", version: 2))
                throw RenameRollback()
            }
        }
        #expect(try await storage.currentSchemaVersion(for: "OldKit") == 1,
                "the ledger row must roll back with the transaction")

        let otherLayout = SchemaDeclaration(kitID: "OtherKit", version: 1, tables: [
            TableDeclaration(name: "extra", columns: [.uuid("id"), .int("count")], primaryKey: ["id"]),
        ])
        do {
            try await storage.migrate(to: otherLayout)
            #expect(try await storage.currentSchemaVersion(for: "OtherKit") == 1)
        } catch {
            Issue.record("the rolled-back table must not stay registered, so OtherKit may declare it; got \(error)")
        }
        await storage.close()
    }
}
