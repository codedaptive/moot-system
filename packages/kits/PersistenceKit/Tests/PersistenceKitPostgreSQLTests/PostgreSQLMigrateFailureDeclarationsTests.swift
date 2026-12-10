// PostgreSQLMigrateFailureDeclarationsTests.swift
//
// The PostgreSQL leg of the migrate-failure contract. A refused migrate creates no
// table and leaves the merged schema declaration and the stored version as they
// were: the ladder-hole check runs before any user-table DDL. A migrate whose first
// pending hop fails leaves the merged declaration and the stored version as they
// were, and creates no table that the failed hop was to create: PostgreSQL creates
// the migrate's declared tables inside the first pending hop's transaction (S-88),
// so the rollback takes them away. A migrate whose later hop fails keeps the
// committed layout and records it in the merged declaration (S-89). The cases:
//
//   V1 a ladder hole (no hop starts at the stored version), outside a transaction
//   V2 a first hop that fails at its second operation, outside a transaction
//   T1 (S-88) the same failure, with side_table declared: side_table is absent
//   T1c T1 inside a transaction that catches the failure and commits
//   T2 (S-89) a later hop fails after an earlier hop committed, outside a transaction
//   K-643 (a) a nil-start target at version 3 whose hop 2 to 3 fails on a populated
//      `records`: the registry holds the target's version, indices and ladder, and
//      `records` at the hop-1 layout; the ledger holds 2; no hop-3 column is on disk
//   K-643 (b) the same nil-start ladder on an empty database, every hop committing: the
//      registry holds the target version, indices, ladder and columns; the ledger
//      holds the target version
//
// The failing hop of V2, T1 and T1c is the pinned first-hop failure of K-631: an ADD
// COLUMN of `score` (INT NOT NULL DEFAULT 0), which backfills the seeded row, then an
// ADD COLUMN of `ref_id` (UUID NOT NULL, no default), which PostgreSQL cannot add to
// a populated table. The failure throws StorageError.migrationFailed(version: 2, _).
//
// PostgreSQL's migrate never joins the owner's transaction. Each hop runs on a pool
// connection of its own, which is why the caught-then-committed case (T1c) uses a
// pool of two connections: the owner's transaction holds one.
//
// Every case is live on POSTGRES_TEST_URL. Without it the `.freshPostgreSQLDatabase`
// trait reports each case skipped, or failed when POSTGRES_TEST_REQUIRED is exactly
// 1, before the body runs, so no case passes without a run.
// Each case runs on a database of its own, so the table list sees only what the
// case did.
//
// K-643 is a nil start: the target kit has no registered declaration, which does not
// mean its persisted ledger is absent. The fixtures use older physical tables and a
// ledger without an in-memory declaration. Case (a) seeds `records` through a separate
// storage instance and a second kit first. The target then
// starts with an empty registry, so its first publish carries its own kit id and
// version, and `records` is populated when hop 2 to 3 runs. Seeding on the target's
// own instance would have published the seeding kit's id and version instead.
//
// The declaration is read through the backend actor, which is internal and
// reached through @testable import. No public API is added for the test.

import Foundation
import PersistenceKit
@testable import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Testing

struct PostgreSQLMigrateFailureDeclarationsTests {

    // MARK: - V1 and V2: outside a transaction

    /// V1. A migrate from stored version 1 to 3 has no hop from 1, so it is refused.
    /// The refusal must come before the new table is created.
    @Test("V1 PostgreSQL ladder hole outside a transaction leaves declarations",
          .freshPostgreSQLDatabase)
    func postgresLadderHoleOutsideTransactionLeavesDeclarations() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await withStorage(url) { storage in
            try await storage.open(schema: Self.baseLayout())
            let before = try await tables(in: url)
            do {
                try await storage.migrate(to: Self.holeLayout())
                Issue.record("a migrate with no hop from the stored version must be refused")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 1, "the refusal must name the stored version 1")
            } catch {
                Issue.record("expected the ladder-hole refusal, got \(error)")
            }
            try await expectDeclarationsUnchanged(storage, url: url, before: before)
        }
    }

    /// V2. The pinned first hop (K-631) fails at its second operation, so the hop is
    /// undone whole. The `score` column its first operation added must not survive.
    @Test("V2 PostgreSQL failed hop outside a transaction leaves declarations",
          .freshPostgreSQLDatabase)
    func postgresFailedHopOutsideTransactionLeavesDeclarations() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await withStorage(url) { storage in
            try await storage.open(schema: Self.baseLayout())
            _ = try await seedRecord(storage)
            let before = try await tables(in: url)
            do {
                try await storage.migrate(to: Self.failingLayout())
                Issue.record("a hop whose second operation fails must throw")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 2, "the failed hop is the 1 to 2 hop, so the error names version 2 (\(version))")
            } catch {
                Issue.record("expected migrationFailed from the failed hop, got \(error)")
            }
            try await expectDeclarationsUnchanged(storage, url: url, before: before)
        }
    }

    // MARK: - T1 and T1c: a failed first hop takes the tables it declared (S-88)

    /// T1 (S-88). The pinned first hop fails outside a transaction. The migrate declares
    /// `side_table` for the first time, and PostgreSQL creates it inside the hop's
    /// transaction, so the rollback takes it. The merged declaration and the stored
    /// version stay as they were.
    @Test("T1 PostgreSQL failed first hop outside a transaction drops the new table",
          .freshPostgreSQLDatabase)
    func postgresFailedFirstHopOutsideTransactionDropsNewTable() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await withStorage(url) { storage in
            try await storage.open(schema: Self.baseLayout())
            _ = try await seedRecord(storage)
            let before = try await tables(in: url)
            do {
                try await storage.migrate(to: Self.firstHopFailingLayout())
                Issue.record("a first hop whose second operation fails must throw")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 2, "the failed hop is the 1 to 2 hop, so the error names version 2 (\(version))")
            } catch {
                Issue.record("expected migrationFailed from the failed first hop, got \(error)")
            }
            await expectSideTableRefused(storage)
            try await expectDeclarationsUnchanged(storage, url: url, before: before)
        }
    }

    /// T1c (S-88). T1 caught inside a transaction that then commits. PostgreSQL's
    /// migrate runs on its own connection, so the owner's commit carries nothing the
    /// failed migrate created.
    @Test("T1c PostgreSQL failed first hop caught then committed drops the new table",
          .freshPostgreSQLDatabase)
    func postgresFailedFirstHopCaughtThenCommittedDropsNewTable() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await withStorage(url) { storage in
            try await storage.open(schema: Self.baseLayout())
            _ = try await seedRecord(storage)
            let before = try await tables(in: url)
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
            await expectSideTableRefused(storage)
            try await expectDeclarationsUnchanged(storage, url: url, before: before)
        }
    }

    // MARK: - T2: a later hop's failure keeps the committed layout (S-89)

    /// T2 (S-89). Hop 1 to 2 commits, then hop 2 to 3 fails. The stored version is 2,
    /// the merged declaration records the committed layout and `linked`, and the
    /// committed `ref_id` takes and returns typed UUIDs.
    @Test("T2 PostgreSQL later hop failure outside a transaction keeps the committed layout",
          .freshPostgreSQLDatabase)
    func postgresLaterHopFailureOutsideTransactionKeepsCommittedLayout() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await withStorage(url) { storage in
            try await storage.open(schema: Self.baseLayout())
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
        }
    }

    /// R-260: CREATE IF NOT EXISTS leaves the older physical table in place on
    /// a fresh instance. No columns from an uncommitted hop may enter its SELECT list.
    @Test(.freshPostgreSQLDatabase)
    func postgresLaterHopFailureOnReopenedEstateKeepsCommittedLayout() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        var seeded = UUID()
        try await withStorage(url) { first in
            try await first.open(schema: Self.baseLayout())
            seeded = try await seedRecord(first)
        }
        try await withStorage(url) { reopened in
            do {
                try await reopened.open(schema: Self.laterHopFailingLayout())
                Issue.record("the 2 to 3 hop must fail on the reopened estate")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 3)
            }
            let schema = await reopened.backend.schemaDeclaration
            #expect(schema?.tables.first { $0.name == "records" }?.columns.map(\.name)
                    == ["id", "name", "ref_id"], "reopened records must register only committed columns")
            let rows = try await reopened.rowStore.query(table: "records")
            #expect(rows.count == 1)
            #expect(rows.first?["id"] == .uuid(seeded))
            #expect(rows.first?["name"] == .text("seed"))
            #expect(rows.first?["score"] == nil)
            #expect(rows.first?["tag"] == nil)
            try await expectCommittedHopKept(reopened, seeded: seeded)
            // The raw connection is not pinned to the storage pool's estate search path.
            let physicalColumns = try await PostgreSQLTestDatabase.strings("""
                SELECT column_name::text FROM information_schema.columns
                WHERE table_schema = '\(PostgreSQLStorage.estateSchemaName)' AND table_name = 'records'
                ORDER BY ordinal_position
                """, in: url)
            #expect(physicalColumns == ["id", "name", "ref_id"])
        }
    }

    // MARK: - K-643: a nil-start target, with a later hop that fails and with none

    /// K-643 (a). A nil-start target at version 3 on a `records` table another kit
    /// seeded at the base layout, with one row. Hop 1 to 2 adds `ref_id` and commits.
    /// Hop 2 to 3 adds `score`, then `tag`, which fails on the populated table, so the
    /// hop rolls back. The registry holds the target's kit id, version, indices and
    /// ladder, and `records` at the hop-1 layout; the ledger holds 2.
    @Test("K-643 (a) PostgreSQL nil-start target whose later hop fails registers the committed layout",
          .freshPostgreSQLDatabase)
    func postgresNilStartLaterHopFailureRegistersCommittedLayout() async throws {
        let url = try #require(PostgreSQLTestDatabase.url)
        try await withStorage(url) { seeder in
            try await seeder.open(schema: Self.seedLayout())
            _ = try await seedRecord(seeder)
        }
        try await withStorage(url) { storage in
            do {
                try await storage.open(schema: Self.nilStartLayout())
                Issue.record("hop 2 to 3 must fail: tag cannot be added NOT NULL with no default to a populated records")
            } catch StorageError.migrationFailed(let version, _) {
                #expect(version == 3, "the failed hop is the 2 to 3 hop, so the error names version 3 (\(version))")
            } catch {
                Issue.record("expected migrationFailed from the 2 to 3 hop, got \(error)")
            }
            #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 2,
                    "the ledger must hold the last committed hop's version, 2")
            let schema = await storage.backend.schemaDeclaration
            #expect(schema?.version == 3, "the registry must hold the target version, 3 (have \(schema?.version ?? -1))")
            #expect(schema?.kitID == Self.kitID,
                    "the registry must hold the target kit id, \(Self.kitID) (have \(schema?.kitID ?? ""))")
            #expect(schema?.indices.map(\.name) == ["records_name_idx"],
                    "the registry must hold the target indices (have \(schema?.indices.map(\.name) ?? []))")
            #expect(Self.ladder(schema?.migrations ?? []) == ["0->1", "1->2", "2->3"],
                    "the registry must hold the target ladder (have \(Self.ladder(schema?.migrations ?? [])))")
            let registered = schema?.tables.first { $0.name == "records" }?.columns.map(\.name)
            #expect(registered == ["id", "name", "ref_id"],
                    "records must register the hop-1 layout, with no hop-3 column (have \(registered ?? []))")
            let physical = try await PostgreSQLTestDatabase.strings("""
                SELECT column_name::text FROM information_schema.columns
                WHERE table_schema = '\(PostgreSQLStorage.estateSchemaName)' AND table_name = 'records'
                ORDER BY ordinal_position
                """, in: url)
            #expect(physical == ["id", "name", "ref_id"],
                    "the failed hop must leave no hop-3 column on disk (have \(physical))")
        }
    }

    /// K-643 (b). The same nil-start ladder on an empty database, where every hop
    /// commits. The ledger and the registry hold the target version, the target
    /// indices, the full ladder and the target columns of `records`; the registry
    /// also holds the target kit id.
    @Test("K-643 (b) PostgreSQL nil-start target with every hop committing registers the target layout",
          .freshPostgreSQLDatabase)
    func postgresNilStartSuccessRegistersTargetLayout() async throws {
        let url = try #require(PostgreSQLTestDatabase.url)
        try await withStorage(url) { storage in
            try await storage.open(schema: Self.nilStartLayout())
            #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 3,
                    "the ledger must hold the target version, 3")
            let schema = await storage.backend.schemaDeclaration
            #expect(schema?.version == 3, "the registry must hold the target version, 3 (have \(schema?.version ?? -1))")
            #expect(schema?.kitID == Self.kitID,
                    "the registry must hold the target kit id, \(Self.kitID) (have \(schema?.kitID ?? ""))")
            #expect(schema?.indices.map(\.name) == ["records_name_idx"],
                    "the registry must hold the target indices (have \(schema?.indices.map(\.name) ?? []))")
            #expect(Self.ladder(schema?.migrations ?? []) == ["0->1", "1->2", "2->3"],
                    "the registry must hold the full ladder (have \(Self.ladder(schema?.migrations ?? [])))")
            let registered = schema?.tables.first { $0.name == "records" }?.columns.map(\.name)
            #expect(registered == ["id", "name", "ref_id", "score", "tag"],
                    "records must register the target layout (have \(registered ?? []))")
            let physical = try await PostgreSQLTestDatabase.strings("""
                SELECT column_name::text FROM information_schema.columns
                WHERE table_schema = '\(PostgreSQLStorage.estateSchemaName)' AND table_name = 'records'
                ORDER BY ordinal_position
                """, in: url)
            #expect(physical == ["id", "name", "ref_id", "score", "tag"],
                    "records must be on disk at the target layout (have \(physical))")
        }
    }
}
