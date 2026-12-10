// MigrateCacheTests+CacheEviction.swift
// MigrateCacheTests: migrate, open-time migration and replayLadder evict the warm cached row.

import Testing
import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport

extension MigrateCacheTests {

    /// A migration that drops a column must reach the next read. The warm entry still
    /// carries `legacy`, so before the fix the read after `migrate(to:)` returns it.
    @Test("migrate that drops a column evicts the warm cached row")
    func migrateDropColumnEvictsCachedRow() async throws {
        let dir = try PersistenceScratchDirectory.directory("migrate-drop-column-cache")
        let url = dir.appendingPathComponent("estate.sqlite")
        let id = UUID()
        try await writeUncachedEstate(url, id: id)
        let estate = try await makeCachingStorage(url, schema: Self.v1)
        try await warm(estate, id)

        try await estate.migrate(to: Self.v2)

        let after = try await row(estate, id)
        #expect(Set(try #require(after).values.keys) == Set(["id", "name"]),
                "the row must have exactly the surviving table columns")
        let shown = String(describing: after?["legacy"])
        #expect(after?["name"] == .text("a"), "the row survives the migration")
        #expect(after?["legacy"] == nil,
                "the migration dropped legacy, so the next read must not return it (the read returned \(shown))")
        await estate.close()
    }

    /// The 1 to 2 hop commits before the 2 to 3 hop fails, so `migrate(to:)` throws with
    /// the drop already durable. The read afterwards must not return `legacy` from the
    /// warm entry. No fault injection: the failing hop is ADD COLUMN on a missing table.
    @Test("migrate that throws after a committed hop evicts the warm cached row")
    func migrateFailureAfterCommittedHopEvictsCachedRow() async throws {
        let dir = try PersistenceScratchDirectory.directory("migrate-failure-cache")
        let url = dir.appendingPathComponent("estate.sqlite")
        let id = UUID()
        try await writeUncachedEstate(url, id: id)
        let estate = try await makeCachingStorage(url, schema: Self.v1)
        try await warm(estate, id)

        await #expect(throws: (any Error).self,
                      "the 2 to 3 hop adds a column to a table that does not exist, so migrate must throw") {
            try await estate.migrate(to: Self.v3Failing)
        }

        let after = try await row(estate, id)
        #expect(Set(try #require(after).values.keys) == Set(["id", "name"]),
                "the row must have exactly the surviving table columns")
        let shown = String(describing: after?["legacy"])
        #expect(after?["legacy"] == nil,
                "the 1 to 2 hop committed before the failure, so the read must not return legacy (the read returned \(shown))")
        await estate.close()
    }

    /// The open-time migration: a second `open(schema:)` at version 2 on the same
    /// instance runs the 1 to 2 hop. The warm entry must not outlive the dropped column.
    @Test("open at a higher version evicts the warm cached row")
    func openSchemaMigrationEvictsCachedRow() async throws {
        let dir = try PersistenceScratchDirectory.directory("open-schema-migration-cache")
        let url = dir.appendingPathComponent("estate.sqlite")
        let id = UUID()
        try await writeUncachedEstate(url, id: id)
        let estate = try await makeCachingStorage(url, schema: Self.v1)
        try await warm(estate, id)

        try await estate.open(schema: Self.v2)

        let after = try await row(estate, id)
        #expect(Set(try #require(after).values.keys) == Set(["id", "name"]),
                "the row must have exactly the surviving table columns")
        let shown = String(describing: after?["legacy"])
        #expect(after?["name"] == .text("a"), "the row survives the open-time migration")
        #expect(after?["legacy"] == nil,
                "the open-time migration dropped legacy, so the next read must not return it (the read returned \(shown))")
        await estate.close()
    }

    /// `replayLadder` replays the 1 to 2 hop without touching the ledger, so the stored
    /// version stays 1 while the column goes. The warm entry must not outlive the column.
    @Test("replayLadder evicts the warm cached row")
    func replayLadderEvictsCachedRow() async throws {
        let dir = try PersistenceScratchDirectory.directory("replay-ladder-cache")
        let url = dir.appendingPathComponent("estate.sqlite")
        let id = UUID()
        try await writeUncachedEstate(url, id: id)
        let estate = try await makeCachingStorage(url, schema: Self.v1)
        try await warm(estate, id)

        try await estate.replayLadder(schema: Self.v2, fromVersion: 1)

        let after = try await row(estate, id)
        #expect(Set(try #require(after).values.keys) == Set(["id", "name"]),
                "the row must have exactly the surviving table columns")
        let shown = String(describing: after?["legacy"])
        #expect(after?["name"] == .text("a"), "the row survives the ladder replay")
        #expect(after?["legacy"] == nil,
                "the replayed hop dropped legacy, so the next read must not return it (the read returned \(shown))")
        await estate.close()
    }
}
