// SchemaKitRenameTests.swift
//
// `Storage.renameSchemaKit(from:to:)` on the SQLite backend (SPEC I-7a):
// the ledger row moves with its version, a second call is a no-op, both
// ids present is a reported conflict, and a store opened under the new id
// does NOT replay its ladder. The replay probe is a migration step that
// inserts one row into a probe table: one row means the ladder ran once,
// at the original open; a second row means it replayed.
//
// Table ownership (ruling S-23). Each table belongs to the kit id that
// declared it in the SQLite read-time registry. A different kit may declare
// the same table only with an identical layout; a differing layout is a
// constraint violation. A `.renamed` outcome moves every table the old id
// owns to the new id as soon as the ledger UPDATE succeeds, so a migrate
// under the new id later in the same transaction is the owner, and the move
// is undone when that transaction rolls back. `.noRow` and `.conflict` move
// no table. The ownership tests use `drawers`, because the inventory snapshot
// reads only `drawers` and `nodes`.
//
// Declarations (ruling S-50). The declaration entries a migrate replaces
// inside a transaction belong to that transaction. The tests in
// SchemaKitRenameTests+Declarations.swift require a rollback to put them back
// and a commit to keep them.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import Testing
import PersistenceKitTestSupport

@Suite(.persistenceScratchDirectory)
struct SchemaKitRenameTests {

    @Test func rowMovesWithItsVersionAndSecondCallIsNoOp() async throws {
        let storage = try makeStorage()
        try await storage.open(schema: ladder(kitID: "OldKit"))
        #expect(try await storage.currentSchemaVersion(for: "OldKit") == 3)
        #expect(try await probeRows(storage) == 1)

        let first = try await storage.renameSchemaKit(from: "OldKit", to: "NewKit")
        #expect(first == .renamed(version: 3))
        #expect(try await storage.currentSchemaVersion(for: "NewKit") == 3)
        #expect(try await storage.currentSchemaVersion(for: "OldKit") == 0)

        let second = try await storage.renameSchemaKit(from: "OldKit", to: "NewKit")
        #expect(second == .noRow)
        #expect(try await storage.currentSchemaVersion(for: "NewKit") == 3)
        await storage.close()
    }

    @Test func storeOpenedUnderTheNewIdDoesNotReplayItsLadder() async throws {
        let storage = try makeStorage()
        try await storage.open(schema: ladder(kitID: "OldKit"))
        #expect(try await probeRows(storage) == 1)
        _ = try await storage.renameSchemaKit(from: "OldKit", to: "NewKit")

        // The renamed store finds its row and runs nothing.
        try await storage.open(schema: ladder(kitID: "NewKit"))
        #expect(try await probeRows(storage) == 1)
        #expect(try await storage.currentSchemaVersion(for: "NewKit") == 3)

        // Control: an id with no row replays from version 0. This is the
        // failure the rename exists to prevent.
        try await storage.open(schema: ladder(kitID: "UnrenamedKit"))
        #expect(try await probeRows(storage) == 2)
        await storage.close()
    }

    @Test func bothIdsPresentIsAConflictThatChangesNothing() async throws {
        let storage = try makeStorage()
        try await storage.open(schema: SchemaDeclaration(kitID: "OldKit", version: 1, tables: []))
        try await storage.open(schema: SchemaDeclaration(kitID: "NewKit", version: 2, tables: []))

        let outcome = try await storage.renameSchemaKit(from: "OldKit", to: "NewKit")
        #expect(outcome == .conflict(oldVersion: 1, newVersion: 2))
        #expect(try await storage.currentSchemaVersion(for: "OldKit") == 1)
        #expect(try await storage.currentSchemaVersion(for: "NewKit") == 2)
        await storage.close()
    }

    @Test func otherRowsAreUntouched() async throws {
        let storage = try makeStorage()
        try await storage.open(schema: SchemaDeclaration(kitID: "OldKit", version: 4, tables: []))
        try await storage.open(schema: SchemaDeclaration(kitID: "Bystander", version: 7, tables: []))
        _ = try await storage.renameSchemaKit(from: "OldKit", to: "NewKit")
        #expect(try await storage.currentSchemaVersion(for: "Bystander") == 7)
        #expect(try await storage.currentSchemaVersion(for: "NewKit") == 4)
        await storage.close()
    }

    // MARK: - Table ownership (ruling S-23)

    /// A `.renamed` outcome moves the tables the old id owns. A migrate under
    /// the new id with a differing layout then replaces the declaration, and
    /// the typed read and the inventory snapshot both show the new column.
    @Test func renameMovesTableOwnershipSoMigrateUnderNewIdReplacesDeclaration() async throws {
        let storage = try makeStorage()
        try await storage.migrate(to: Self.baseLayout(kitID: "OldKit"))

        let outcome = try await storage.renameSchemaKit(from: "OldKit", to: "NewKit")
        #expect(outcome == .renamed(version: 1))

        try await storage.migrate(to: Self.changedLayout(kitID: "NewKit", version: 2))
        #expect(try await storage.currentSchemaVersion(for: "NewKit") == 2)

        let refID = UUID()
        try await seedDrawer(storage, refID: refID)
        try await expectRefIDShape(storage, refID: refID)
        await storage.close()
    }

    /// The move takes effect before the enclosing transaction commits. A rename
    /// and a migrate under the new id in one block succeed, and the new shape
    /// holds after the commit.
    @Test func renameInsideTransactionMovesOwnershipBeforeCommit() async throws {
        let storage = try makeStorage()
        try await storage.migrate(to: Self.baseLayout(kitID: "OldKit"))

        try await storage.transaction { _ in
            let outcome = try await storage.renameSchemaKit(from: "OldKit", to: "NewKit")
            #expect(outcome == .renamed(version: 1))
            try await storage.migrate(to: Self.changedLayout(kitID: "NewKit", version: 2))
        }

        #expect(try await storage.currentSchemaVersion(for: "NewKit") == 2)
        let refID = UUID()
        try await seedDrawer(storage, refID: refID)
        try await expectRefIDShape(storage, refID: refID)
        await storage.close()
    }

    /// A rolled-back rename restores ownership to the old id, which still
    /// owns `drawers` afterwards. The new id's differing layout is
    /// refused, and the old id's differing layout replaces the declaration.
    ///
    /// The checks run on one storage in this order, because table ownership is
    /// held by that storage's registry and a second storage on the same file
    /// would start with no registrations. The refused new-id migrate leaves the
    /// estate unchanged, so the old-id migrate that follows is not masked by it.
    @Test func rolledBackRenameLeavesTableOwnershipWithOldId() async throws {
        let storage = try makeStorage()
        try await storage.migrate(to: Self.baseLayout(kitID: "OldKit"))

        await #expect(throws: RenameRollback.self) {
            try await storage.transaction { _ in
                let outcome = try await storage.renameSchemaKit(from: "OldKit", to: "NewKit")
                #expect(outcome == .renamed(version: 1))
                throw RenameRollback()
            }
        }
        #expect(try await storage.currentSchemaVersion(for: "OldKit") == 1,
                "the ledger row must roll back with the transaction")
        #expect(try await storage.currentSchemaVersion(for: "NewKit") == 0,
                "no ledger row may exist under the new id after the rollback")

        await expectNotOwner(storage, kitID: "NewKit", version: 2)

        try await storage.migrate(to: Self.changedLayout(kitID: "OldKit", version: 2))
        #expect(try await storage.currentSchemaVersion(for: "OldKit") == 2)
        let refID = UUID()
        try await seedDrawer(storage, refID: refID)
        try await expectRefIDShape(storage, refID: refID)
        await storage.close()
    }

    /// `.noRow` and `.conflict` renames move no table ownership, so a migrate
    /// under the target id with a differing layout is still refused.
    ///
    /// `.noRow` uses a kit declared at version 0: it owns its tables without a
    /// ledger row, so the test reaches `.noRow` while the old id owns a table.
    /// A rename that moved ownership on every outcome would hand `drawers` to
    /// the target id and let its migrate pass.
    @Test func noRowAndConflictRenamesMoveNoTableOwnership() async throws {
        let orphaned = try makeStorage()
        try await orphaned.migrate(to: SchemaDeclaration(kitID: "OrphanKit", version: 0, tables: Self.baseTables))
        #expect(try await orphaned.currentSchemaVersion(for: "OrphanKit") == 0)

        let noRow = try await orphaned.renameSchemaKit(from: "OrphanKit", to: "TargetKit")
        #expect(noRow == .noRow)
        await expectNotOwner(orphaned, kitID: "TargetKit", version: 1)
        await orphaned.close()

        let conflicted = try makeStorage()
        try await conflicted.migrate(to: Self.baseLayout(kitID: "OldKit"))
        try await conflicted.open(schema: SchemaDeclaration(kitID: "NewKit", version: 2, tables: []))

        let conflict = try await conflicted.renameSchemaKit(from: "OldKit", to: "NewKit")
        #expect(conflict == .conflict(oldVersion: 1, newVersion: 2))
        await expectNotOwner(conflicted, kitID: "NewKit", version: 3)
        await conflicted.close()
    }
}
