// MigrateFailureDeclarationsTests.swift
//
// A migrate that is refused, or whose first pending hop fails, leaves the table
// declarations and the kit's stored version as they were, on the in-memory backend.
// The tables the migrate declared for the first time go with that hop (S-88). A
// migrate whose later hop fails keeps the layout the committed hops wrote, and the
// stored version at the last committed hop (S-89). The cases:
//
//   V1 a ladder hole (no hop starts at the stored version), outside a transaction
//   V2 a first hop that fails at its second operation, outside a transaction
//   V3 V1 inside a transaction that catches the refusal and commits
//   V4 V2 inside a transaction that catches the failure and commits
//   T1 (S-88) the V2 failure, outside a transaction: side_table is gone with the hop
//   T1c T1 inside a transaction that catches the failure and commits
//   T2 (S-89) a later hop fails after an earlier hop committed, outside a transaction
//   T2c T2 inside a transaction that catches the failure and commits
//
// The failing hop of V2, V4, T1 and T1c is the pinned first-hop failure of K-631:
// an ADD COLUMN of `score` (INT NOT NULL DEFAULT 0), which backfills the seeded row,
// then an ADD COLUMN of `ref_id` (UUID NOT NULL, no default), which the backend
// cannot backfill on a populated table. The failure throws
// StorageError.migrationFailed(version: 2, _).
//
// The in-memory backend keeps the table layout in state.tables. It has no owner
// registry and no conflict check, so the layout that T2 and T2c check is read from
// state.tables. The owner recorded by open(schema:) is state.schemaDeclaration. A
// migrate does not replace that declaration, so the checks here show that a migrate
// leaves it alone. They do not prove ownership.
//
// State is read through the state actor, which is internal and reached through
// @testable import. No public API is added for these tests.

import Foundation
import PersistenceKit
@testable import PersistenceKitInMemory
import Testing

@Suite("Migrate failure leaves declarations (InMemory)")
struct MigrateFailureDeclarationsInMemoryTests {

    static let kitID = "MigrateOwner"

    /// `records` at the base layout: a uuid key and one text column.
    private static let baseRecords = TableDeclaration(
        name: "records", columns: [.uuid("id"), .text("name")], primaryKey: ["id"])

    /// `records` after the owner's ADD COLUMN: a nullable uuid `ref_id`.
    private static let changedRecords = TableDeclaration(
        name: "records", columns: [.uuid("id"), .text("name"), .uuid("ref_id", nullable: true)],
        primaryKey: ["id"])

    /// `score`: an INT NOT NULL with default 0, so an ADD COLUMN backfills the rows
    /// the table already holds (K-631).
    private static let scoreColumn = ColumnDeclaration(
        name: "score", type: .int, nullable: false, defaultValue: .int(0))

    /// `records` at the layout the pinned first hop would reach: `score`, then a
    /// NOT NULL `ref_id` with no default that the hop cannot add to a populated table.
    private static let pinnedRecords = TableDeclaration(
        name: "records", columns: [.uuid("id"), .text("name"), scoreColumn, .uuid("ref_id")],
        primaryKey: ["id"])

    /// `records` after the committed hops of T2 and T2c: `ref_id` from hop 1 to 2,
    /// with the failed hop's `score` and `tag` absent. The declared layout is the
    /// one a successful migrate would reach.
    private static let laterRecords = TableDeclaration(
        name: "records",
        columns: [.uuid("id"), .text("name"), .uuid("ref_id", nullable: true), scoreColumn, .uuid("tag")],
        primaryKey: ["id"])

    /// `linked`, a table T2 and T2c declare for the first time. The first pending
    /// hop creates it, so that hop's commit keeps it.
    private static let linkedTable = TableDeclaration(
        name: "linked", columns: [.uuid("id"), .uuid("ref_id", nullable: true)], primaryKey: ["id"])

    /// A table only the hole and failing migrates declare.
    private static let sideTable = TableDeclaration(
        name: "side_table", columns: [.uuid("id"), .text("note")], primaryKey: ["id"])

    /// Version 1 of the owner: `records` at the base layout. The 0 to 1 hop is
    /// empty and gives the ladder a hop below version 1, so stored version 1 is a
    /// real ladder position.
    static func baseLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 1, tables: [baseRecords],
            migrations: [Migration(fromVersion: 0, toVersion: 1, operations: [])])
    }

    /// Version 3 with a hole: no hop starts at 1, and the 0 to 1 hop starts below
    /// it, so a store stamped at 1 is refused (Schema.ladderHasHole).
    private static func holeLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 3, tables: [changedRecords, sideTable],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 2, toVersion: 3, operations: [
                    .addColumn(table: "records", column: .uuid("ref_id", nullable: true)),
                ]),
            ])
    }

    /// Version 2 whose only hop fails at its second operation (K-631). The layout
    /// also declares `side_table`, which the migrate creates in the hop's first
    /// pending transaction (S-88), so the failed hop must take it away.
    private static func failingLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 2, tables: [pinnedRecords, sideTable],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                .addColumn(table: "records", column: scoreColumn),
                .addColumn(table: "records", column: .uuid("ref_id")),
            ])])
    }

    /// Version 3 whose hop 2 to 3 fails (T2, T2c). Hop 1 to 2 commits first and adds
    /// `ref_id`. Hop 2 to 3 adds `score`, then `tag`, which cannot be added NOT NULL
    /// with no default to a populated table.
    private static func laterHopFailingLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 3, tables: [laterRecords, linkedTable],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 1, toVersion: 2, operations: [
                    .addColumn(table: "records", column: .uuid("ref_id", nullable: true)),
                ]),
                Migration(fromVersion: 2, toVersion: 3, operations: [
                    .addColumn(table: "records", column: scoreColumn),
                    .addColumn(table: "records", column: .uuid("tag")),
                ]),
            ])
    }

    /// A fixed UUID the owner writes into `ref_id` in T2 and T2c, so a failure
    /// message names the same value on every run.
    static let refID = UUID(uuidString: "5E1F0000-0000-4000-8000-000000000001")!

    /// V1. A migrate from stored version 1 to 3 has no hop from 1, so it is refused.
    /// The refusal must come before the new table is created.
    @Test func inMemoryLadderHoleOutsideTransactionLeavesDeclarations() async throws {
        let storage = makeStorage()
        try await openBase(storage)
        do {
            try await storage.migrate(to: Self.holeLayout())
            Issue.record("a migrate with no hop from the stored version must be refused")
        } catch StorageError.migrationFailed(let version, _) {
            #expect(version == 1, "the refusal must name the stored version 1")
        } catch {
            Issue.record("expected the ladder-hole refusal, got \(error)")
        }
        try await expectDeclarationsUnchanged(storage)
    }

    /// V2. The pinned first hop (K-631) fails at its second operation, so the call is
    /// undone from entry. The `score` column the hop's first operation added must not
    /// survive, and neither must `side_table`, which the call created before the hop ran.
    @Test func inMemoryFailedHopOutsideTransactionLeavesDeclarations() async throws {
        let storage = makeStorage()
        try await openBase(storage)
        do {
            try await storage.migrate(to: Self.failingLayout())
            Issue.record("a hop whose second operation fails must throw")
        } catch StorageError.migrationFailed(let version, _) {
            #expect(version == 2, "the failed hop is the 1 to 2 hop, so the error names version 2 (\(version))")
        } catch {
            Issue.record("expected migrationFailed from the failed hop, got \(error)")
        }
        try await expectDeclarationsUnchanged(storage)
    }

    /// V3. The refusal of V1, caught inside a transaction that then commits. The
    /// commit must not carry any declaration the refused migrate would have written.
    @Test func inMemoryLadderHoleCaughtThenCommittedLeavesDeclarations() async throws {
        let storage = makeStorage()
        try await openBase(storage)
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
        try await expectDeclarationsUnchanged(storage)
    }

    /// V4. The failed hop of V2, caught inside a transaction that then commits.
    /// Neither the hop's first operation nor `side_table` may survive the commit.
    @Test func inMemoryFailedHopCaughtThenCommittedLeavesDeclarations() async throws {
        let storage = makeStorage()
        try await openBase(storage)
        try await storage.transaction { _ in
            do {
                try await storage.migrate(to: Self.failingLayout())
                Issue.record("a hop whose second operation fails must throw")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 2, "the failed hop is the 1 to 2 hop, so the error names version 2 (\(version))")
            } catch {
                Issue.record("expected migrationFailed from the failed hop, got \(error)")
            }
        }
        try await expectDeclarationsUnchanged(storage)
    }

    /// T1 (S-88). The pinned first hop fails outside a transaction. `side_table` is a
    /// table this migrate declares for the first time, so the failed hop takes it away
    /// with the rest of the call.
    @Test func inMemoryFailedFirstHopOutsideTransactionDropsNewTable() async throws {
        let storage = makeStorage()
        try await openBase(storage)
        do {
            try await storage.migrate(to: Self.failingLayout())
            Issue.record("a first hop whose second operation fails must throw")
        } catch StorageError.migrationFailed(let version, _) {
            #expect(version == 2, "the failed hop is the 1 to 2 hop, so the error names version 2 (\(version))")
        } catch {
            Issue.record("expected migrationFailed from the failed first hop, got \(error)")
        }
        await expectSideTableRefused(storage)
        try await expectDeclarationsUnchanged(storage)
    }

    /// T1c (S-88). T1 caught inside a transaction that then commits. The commit must
    /// not carry `side_table` or the failed hop's columns.
    @Test func inMemoryFailedFirstHopCaughtThenCommittedDropsNewTable() async throws {
        let storage = makeStorage()
        try await openBase(storage)
        try await storage.transaction { _ in
            do {
                try await storage.migrate(to: Self.failingLayout())
                Issue.record("a first hop whose second operation fails must throw")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 2, "the failed hop is the 1 to 2 hop, so the error names version 2 (\(version))")
            } catch {
                Issue.record("expected migrationFailed from the failed first hop, got \(error)")
            }
        }
        await expectSideTableRefused(storage)
        try await expectDeclarationsUnchanged(storage)
    }

    /// T2 (S-89). Hop 1 to 2 commits, then hop 2 to 3 fails. The stored version is 2,
    /// the committed `ref_id` takes and returns typed UUIDs, the failed hop's columns
    /// are absent, and `linked` exists.
    @Test func inMemoryLaterHopFailureOutsideTransactionKeepsCommittedLayout() async throws {
        let storage = makeStorage()
        let seeded = try await openBase(storage)
        do {
            try await storage.migrate(to: Self.laterHopFailingLayout())
            Issue.record("a later hop whose second operation fails must throw")
        } catch StorageError.migrationFailed(let version, _) {
            #expect(version == 3, "the failed hop is the 2 to 3 hop, so the error names version 3 (\(version))")
        } catch {
            Issue.record("expected migrationFailed from the later hop, got \(error)")
        }
        try await expectCommittedHopKept(storage, seeded: seeded)
    }

    /// T2c (S-89). T2 caught inside a transaction that then commits. The commit must
    /// keep the committed layout and the committed version.
    @Test func inMemoryLaterHopFailureCaughtThenCommittedKeepsCommittedLayout() async throws {
        let storage = makeStorage()
        let seeded = try await openBase(storage)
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
    }
}
