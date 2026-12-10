// MigrateCacheFixtures.swift
// MigrateCacheTests setup: the caching and uncached estates, the row read and the warm-up.

import Testing
import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport

extension MigrateCacheTests {

    /// An estate with caching enabled, opened with `schema`, at `url`.
    func makeCachingStorage(_ url: URL, schema: SchemaDeclaration) async throws -> SQLiteStorage {
        let storage = try SQLiteStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .sqlite(url: url, busyTimeout: 5), cacheConfig: Self.cacheConfig
        ))
        try await storage.open(schema: schema)
        return storage
    }

    /// Seeds an estate with one `things` row carrying `legacy`, then closes it. Caching
    /// is disabled, so the seed write cannot enqueue an invalidation for a later handle.
    func writeUncachedEstate(_ url: URL, id: UUID) async throws {
        let storage = try SQLiteStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .sqlite(url: url, busyTimeout: 5), cacheConfig: .disabled
        ))
        try await storage.open(schema: Self.v1)
        _ = try await storage.rowStore.insert(table: "things", values: [
            "id": .uuid(id), "name": .text("a"), "legacy": .text("x"),
        ])
        await storage.close()
    }

    func predicate(_ id: UUID) -> StoragePredicate {
        .eq(Column(table: "things", name: "id"), .uuid(id))
    }

    /// The `things` row `id` as `storage` reads it, or nil when the row is absent.
    func row(_ storage: any Storage, _ id: UUID) async throws -> StorageRow? {
        try await storage.rowStore.query(
            table: "things", where: predicate(id), orderBy: [], limit: 1, offset: nil
        ).first
    }

    /// Reads `id` once through the caching handle and requires that the read left the
    /// row in the hot tier, still holding the seeded `legacy` value.
    func warm(_ storage: SQLiteStorage, _ id: UUID) async throws {
        let cache = try #require(storage.rowStore as? CachingRowStore)
        #expect(try await row(storage, id)?["legacy"] == .text("x"),
                "the warm-up read sees the seeded legacy column")
        try #require(await cache.isCached(table: "things", key: id),
                     "the warm-up read must leave the row in the hot tier before the evolution")
    }
}
