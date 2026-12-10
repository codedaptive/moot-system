// OpenExistingCacheTests.swift
//
// `openExisting(schema:)` on PostgreSQL evicts the storage's present-read cache on
// success and on failure, as `open(schema:)` does. A row read before the
// registration is read with `SELECT *` and no declaration, and the hot tier keeps
// what that read decoded. After `openExisting` reads decode by the declared
// types, so an entry that survived would answer with the old decoding.
//
// The legacy layout: a raw `legacy(id UUID, made TIMESTAMPTZ)` table holds one
// row. Before registration no column is decoded and the row reads as an empty
// row; declared, `made` reads as a `Date`, so the two decodings differ.
//
// The estate is written and closed through an uncached store before the caching
// handle is opened, so no write invalidation is pending when the row is warmed.
//
// Live: each case runs on a database of its own (`.freshPostgreSQLDatabase`).
// Without POSTGRES_TEST_URL each is a recorded skip, or a failure when
// POSTGRES_TEST_REQUIRED is exactly 1, so only a live run proves them.

import Foundation
import PersistenceKit
import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Testing

private let legacyID = UUID()
private let madeText = "2026-03-04T05:06:07.000Z"

private let createLegacy = "CREATE TABLE legacy (id UUID PRIMARY KEY, made TIMESTAMPTZ)"
private let seedLegacy = "INSERT INTO legacy (id, made) VALUES ('\(legacyID.uuidString)', '\(madeText)')"

/// The raw setup under kit `legacy` at version 3: the hops are raw SQL, so the
/// setup store declares no table.
private let legacySetup = SchemaDeclaration(
    kitID: "legacy", version: 3, tables: [],
    migrations: [
        Migration(fromVersion: 0, toVersion: 1, operations: [
            .custom(sqlite: createLegacy, postgresql: createLegacy),
        ]),
        Migration(fromVersion: 1, toVersion: 2, operations: [
            .custom(sqlite: seedLegacy, postgresql: seedLegacy),
        ]),
        Migration(fromVersion: 2, toVersion: 3, operations: []),
    ])

/// `legacy(id uuid, made timestamp)` as the registering store declares it.
private func legacySchema(version: Int) -> SchemaDeclaration {
    SchemaDeclaration(
        kitID: "legacy", version: version,
        tables: [TableDeclaration(
            name: "legacy", columns: [.uuid("id"), .timestamp("made")], primaryKey: ["id"])])
}

private let cacheConfig = EstateCacheConfig(enabled: true, ceilingBytes: 1 << 20, sensitivityThreshold: 0)

struct OpenExistingCachePostgreSQLTests {

    /// Writes the legacy estate through an uncached store, then closes it.
    private func writeLegacyEstate(_ url: String) async throws {
        let setup = PostgreSQLStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .postgresql(connectionString: url, poolSize: 2), cacheConfig: .disabled))
        try await setup.open(schema: legacySetup)
        await setup.close()
    }

    /// A caching store on the legacy estate with the `legacy` table not yet
    /// registered, and the `legacy` row read once so the hot tier holds it.
    private func warmStorage(_ url: String) async throws -> (PostgreSQLStorage, CachingRowStore) {
        try await writeLegacyEstate(url)
        let storage = PostgreSQLStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .postgresql(connectionString: url, poolSize: 2), cacheConfig: cacheConfig))
        let cache = try #require(storage.rowStore as? CachingRowStore)
        let before = try await readLegacy(storage)
        #expect(before["made"] == nil, "an unregistered table decodes no column, so made is absent")
        try #require(await cache.isCached(table: "legacy", key: legacyID),
                     "the read must leave the row in the hot tier before openExisting")
        return (storage, cache)
    }

    /// The `legacy` row, read by key through the storage's row store.
    private func readLegacy(_ storage: PostgreSQLStorage) async throws -> StorageRow {
        let rows = try await storage.rowStore.query(
            table: "legacy", where: .eq(Column(table: "legacy", name: "id"), .uuid(legacyID)),
            orderBy: [], limit: 1, offset: nil)
        return try #require(rows.first)
    }

    /// The warm entry is the row as read without a declaration. After a successful
    /// openExisting the next read decodes `made` by its declared type, and the
    /// entry is gone.
    @Test(.freshPostgreSQLDatabase) func openExistingEvictsWarmRowOnSuccess() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let (storage, cache) = try await warmStorage(url)

        try await storage.openExisting(schema: legacySchema(version: 3))

        #expect(await cache.isCached(table: "legacy", key: legacyID) == false,
                "a successful openExisting must evict the present-read cache")
        let after = try await readLegacy(storage)
        let expected = try #require(ISO8601.date(from: madeText))
        #expect(after["made"] == .timestamp(expected),
                "after registration made reads as its declared timestamp (the read returned \(String(describing: after["made"])))")
        #expect(after["id"] == .uuid(legacyID))
        await storage.close()
    }

    /// A refused openExisting (the stored ledger version differs from the declared
    /// one) evicts the cache as well, as a failed `open(schema:)` does.
    @Test(.freshPostgreSQLDatabase) func openExistingEvictsWarmRowOnFailure() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let (storage, cache) = try await warmStorage(url)

        await #expect(throws: StorageError.self,
                      "a declaration at version 4 against a ledger at version 3 must be refused") {
            try await storage.openExisting(schema: legacySchema(version: 4))
        }

        #expect(await cache.isCached(table: "legacy", key: legacyID) == false,
                "a refused openExisting must evict the present-read cache")
        await storage.close()
    }
}
