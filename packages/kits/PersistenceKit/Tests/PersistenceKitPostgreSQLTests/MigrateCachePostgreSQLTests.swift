// MigrateCachePostgreSQLTests.swift
//
// PostgreSQL twin of MigrateCacheTests.swift (PERSISTENCEKIT_SPEC B-13 and B-14). The
// evolution paths must evict the storage's own row-store cache, on success and on
// failure: `migrate(to:)`, and the open-time migration (a second `open(schema:)` at a
// higher version on the same instance). PostgreSQL's CacheInvalidator consumes its
// caching handle; migration must evict synchronously regardless of that consumer.
//
// Live only, on POSTGRES_TEST_URL. When it is absent each case is a recorded skip,
// or a failure when POSTGRES_TEST_REQUIRED is exactly 1, so only a live run
// proves these cases ran.

import Foundation
import PersistenceKit
import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Testing

@Suite("PostgreSQL schema evolution and the caching hot tier", .serialized)
struct MigrateCachePostgreSQLTests {

    private static let cacheConfig = EstateCacheConfig(
        enabled: true, ceilingBytes: 1 << 20, sensitivityThreshold: 0
    )

    /// The `things` table at version 2 and later: `legacy` is gone.
    private static let thingsWithoutLegacy: [TableDeclaration] = [
        TableDeclaration(
            name: "things",
            columns: [.uuid("id"), .text("name", nullable: true)],
            primaryKey: ["id"]
        )
    ]

    /// Version 1: `things` carries `legacy`, the column version 2 drops.
    private static let v1 = SchemaDeclaration(
        kitID: "MigrateCachePostgreSQL",
        version: 1,
        tables: [
            TableDeclaration(
                name: "things",
                columns: [.uuid("id"), .text("name", nullable: true), .text("legacy", nullable: true)],
                primaryKey: ["id"]
            )
        ]
    )

    /// Version 2: the 1 to 2 hop drops `legacy` with DROP COLUMN IF EXISTS.
    private static let v2 = SchemaDeclaration(
        kitID: "MigrateCachePostgreSQL",
        version: 2,
        tables: thingsWithoutLegacy,
        migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: [
                .dropColumn(table: "things", columnName: "legacy"),
            ])
        ]
    )

    /// Version 3 for the failure test. The 1 to 2 hop drops `legacy` and commits. The
    /// 2 to 3 hop adds a column to `no_such_table`, which does not exist, so it fails
    /// and its transaction rolls back.
    private static let v3Failing = SchemaDeclaration(
        kitID: "MigrateCachePostgreSQL",
        version: 3,
        tables: thingsWithoutLegacy,
        migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: [
                .dropColumn(table: "things", columnName: "legacy"),
            ]),
            Migration(fromVersion: 2, toVersion: 3, operations: [
                .addColumn(table: "no_such_table", column: .text("extra", nullable: true)),
            ]),
        ]
    )

    /// Run `body` on a storage opened with version 1 on the test's own database
    /// (`.freshPostgreSQLDatabase`), and close the storage on every path. The trait
    /// fails or skips a case with no server before its body runs, so the URL is set here.
    private func withLiveStorage(
        _ body: (PostgreSQLStorage) async throws -> Void
    ) async throws {
        guard let cs = PostgreSQLTestDatabase.url else { return }
        let storage = PostgreSQLStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .postgresql(connectionString: cs, poolSize: 1),
            cacheConfig: Self.cacheConfig))
        do {
            try await storage.open(schema: Self.v1)
            try await body(storage)
        } catch {
            await storage.close()
            throw error
        }
        await storage.close()
    }

    /// The `things` row `id` as `storage` reads it, or nil when the row is absent.
    private func row(_ storage: any Storage, _ id: UUID) async throws -> StorageRow? {
        let one: StoragePredicate = .eq(Column(table: "things", name: "id"), .uuid(id))
        return try await storage.rowStore.query(table: "things", where: one).first
    }

    /// Seeds one `things` row carrying `legacy` through the caching handle, then reads it
    /// once and requires that the read left the row in the hot tier.
    private func seedAndWarm(_ storage: PostgreSQLStorage, _ id: UUID) async throws {
        _ = try await storage.rowStore.insert(table: "things", values: [
            "id": .uuid(id), "name": .text("a"), "legacy": .text("x"),
        ])
        // The insert also emits an asynchronous invalidation. Consume it before
        // warming so only schema evolution can evict the entry under test.
        try #require(await storage.waitForCacheInvalidations(1))
        let cache = try #require(storage.rowStore as? CachingRowStore)
        #expect(try await row(storage, id)?["legacy"] == .text("x"),
                "the warm-up read sees the seeded legacy column")
        try #require(await cache.isCached(table: "things", key: id),
                     "the warm-up read must leave the row in the hot tier before the evolution")
    }

    /// A migration that drops a column must reach the next read. The warm entry still
    /// carries `legacy`, so before the fix the read after `migrate(to:)` returns it.
    @Test(.freshPostgreSQLDatabase) func migrateDropColumnEvictsCachedRow() async throws {
        try await withLiveStorage { storage in
            let id = UUID()
            try await seedAndWarm(storage, id)

            try await storage.migrate(to: Self.v2)

            let after = try await row(storage, id)
            let shown = String(describing: after?["legacy"])
            #expect(after?["name"] == .text("a"), "the row survives the migration")
            #expect(after?["legacy"] == nil,
                    "the migration dropped legacy, so the next read must not return it (the read returned \(shown))")
        }
    }

    /// The 1 to 2 hop commits before the 2 to 3 hop fails, so `migrate(to:)` throws with
    /// the drop already durable. The read afterwards must not return `legacy` from the
    /// warm entry. No fault injection: the failing hop is ADD COLUMN on a missing table.
    @Test(.freshPostgreSQLDatabase) func migrateFailureAfterCommittedHopEvictsCachedRow() async throws {
        try await withLiveStorage { storage in
            let id = UUID()
            try await seedAndWarm(storage, id)

            await #expect(throws: (any Error).self,
                          "the 2 to 3 hop adds a column to a table that does not exist, so migrate must throw") {
                try await storage.migrate(to: Self.v3Failing)
            }

            let after = try await row(storage, id)
            let shown = String(describing: after?["legacy"])
            #expect(after?["legacy"] == nil,
                    "the 1 to 2 hop committed before the failure, so the read must not return legacy (the read returned \(shown))")
        }
    }

    /// The open-time migration: a second `open(schema:)` at version 2 on the same
    /// instance runs the 1 to 2 hop. The warm entry must not outlive the dropped column.
    @Test(.freshPostgreSQLDatabase) func openSchemaMigrationEvictsCachedRow() async throws {
        try await withLiveStorage { storage in
            let id = UUID()
            try await seedAndWarm(storage, id)

            try await storage.open(schema: Self.v2)

            let after = try await row(storage, id)
            let shown = String(describing: after?["legacy"])
            #expect(after?["name"] == .text("a"), "the row survives the open-time migration")
            #expect(after?["legacy"] == nil,
                    "the open-time migration dropped legacy, so the next read must not return it (the read returned \(shown))")
        }
    }
}
