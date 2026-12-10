// InMemoryDeclaredIndexTests+MigrationHops.swift
//
// InMemoryDeclaredIndexTests: migration hops and reopening keep the index exact. The suite and its fixtures are in InMemoryDeclaredIndexTests.swift.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
@testable import PersistenceKitInMemory

extension InMemoryDeclaredIndexTests {

    /// An addColumn hop backfills a column a declared index covers; the
    /// backfilled value and a later update of it are both found through the index.
    @Test func addColumnBackfillOfIndexedColumnIsFindable() async throws {
        let storage = try await docsStore(indices: [])
        let tagged = TableDeclaration(
            name: "docs",
            columns: docsTable().columns + [.text("tag")],
            primaryKey: ["id"]
        )
        try await storage.migrate(to: SchemaDeclaration(
            kitID: kit, version: 2, tables: [tagged],
            indices: [IndexDeclaration(name: "ix_docs_tag", table: "docs", columns: ["tag"])],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                .addColumn(table: "docs", column: ColumnDeclaration(
                    name: "tag", type: .text, nullable: false, defaultValue: .text("t")
                )),
            ])]
        ))
        _ = try await storage.rowStore.update(table: "docs", values: ["tag": .text("u")], where: .eq(col("id"), .text("d3")))
        let (backfilled, backfilledVisited) = try await measuringVisits(storage) {
            try await storage.rowStore.count(table: "docs", where: .eq(col("tag"), .text("t")))
        }
        #expect(backfilled == 7)
        #expect(backfilledVisited == 7)
        let (rows, visited) = try await queryVisits(storage, .eq(col("tag"), .text("u")))
        #expect(ids(rows) == ["d3"])
        #expect(visited == 1, "the backfilled column is indexed; visited \(visited)")
    }

    /// The hop registers an index on a column, then adds that column with a
    /// default. The target schema's index list does not name the index, so the
    /// registration after the ladder cannot build it: only the backfill's own
    /// rebuild makes the backfilled values findable.
    @Test func addColumnBackfillUnderHopRegisteredIndexIsFindable() async throws {
        let storage = try await docsStore()
        let originIndex = IndexDeclaration(name: "ix_docs_origin", table: "docs", columns: ["origin"])
        try await storage.migrate(to: SchemaDeclaration(
            kitID: kit, version: 2, tables: [docsTable()], indices: [sourceIndex, abIndex],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                .addIndex(originIndex),
                .addColumn(table: "docs", column: ColumnDeclaration(
                    name: "origin", type: .text, nullable: false, defaultValue: .text("o1")
                )),
            ])]
        ))
        let (found, _) = try await measuringVisits(storage) {
            try await storage.rowStore.count(table: "docs", where: .eq(col("origin"), .text("o1")))
        }
        #expect(found == 8, "every backfilled row is found through the index; found \(found)")
        let (absent, absentVisited) = try await measuringVisits(storage) {
            try await storage.rowStore.count(table: "docs", where: .eq(col("origin"), .text("o2")))
        }
        #expect(absent == 0)
        #expect(absentVisited == 0, "a value no row holds visits nothing; visited \(absentVisited)")
    }

    /// Dropping an indexed column leaves nothing findable through it, as the scan.
    @Test func dropColumnOfIndexedColumnFindsNothing() async throws {
        let storage = try await docsStore()
        try await storage.migrate(to: SchemaDeclaration(
            kitID: kit, version: 2, tables: [docsTable()], indices: [sourceIndex, abIndex],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                .dropColumn(table: "docs", columnName: "source_id"),
            ])]
        ))
        let (rows, visited) = try await queryVisits(storage, source("s1"))
        #expect(rows.isEmpty)
        #expect(visited == 0)
        #expect(try await queried(storage, .or([source("s1")])).isEmpty)
        #expect(try await storage.rowStore.count(table: "docs", where: nil) == 8)
    }

    /// An addIndex hop indexes a populated table. The target schema declares no
    /// index, so only the hop can have registered it.
    @Test func addIndexHopIndexesAPopulatedTable() async throws {
        let storage = try await docsStore(indices: [])
        let (_, before) = try await queryVisits(storage, source("s1"))
        #expect(before == 8)
        try await storage.migrate(to: SchemaDeclaration(
            kitID: kit, version: 2, tables: [docsTable()],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [.addIndex(sourceIndex)])]
        ))
        let (rows, after) = try await queryVisits(storage, source("s1"))
        #expect(ids(rows) == ["d2", "d3"])
        #expect(after == 2, "after the addIndex hop the query should visit 2; visited \(after)")
    }

    @Test func dropIndexHopReturnsToTheScan() async throws {
        let storage = try await docsStore(indices: [sourceIndex])
        let (indexed, before) = try await queryVisits(storage, source("s1"))
        #expect(before == 2)
        try await storage.migrate(to: SchemaDeclaration(
            kitID: kit, version: 2, tables: [docsTable()], indices: [abIndex],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [.dropIndex(name: "ix_docs_source")])]
        ))
        let (scanned, after) = try await queryVisits(storage, source("s1"))
        #expect(scanned == indexed)
        #expect(after == 8, "after the dropIndex hop the query should scan; visited \(after)")
    }

    /// A hop registers an index, then fails on a NOT NULL column with no
    /// default over a populated table. The failed hop restores its start: the
    /// index it registered is gone and the declared index still answers.
    @Test func failedHopDoesNotRegisterItsIndex() async throws {
        let storage = try await docsStore()
        let noteIndex = IndexDeclaration(name: "ix_docs_note", table: "docs", columns: ["note"])
        var failedVersion: Int?
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: kit, version: 2, tables: [docsTable()], indices: [sourceIndex, abIndex, noteIndex],
                migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                    .addIndex(noteIndex),
                    .addColumn(table: "docs", column: ColumnDeclaration(name: "required", type: .text, nullable: false)),
                ])]
            ))
        } catch StorageError.migrationFailed(let version, _) {
            failedVersion = version
        }
        #expect(failedVersion == 2, "the hop should fail with migrationFailed")
        let (_, noteVisited) = try await queryVisits(storage, .eq(col("note"), .text("n0")))
        #expect(noteVisited == 8, "the failed hop registers nothing; visited \(noteVisited)")
        let (rows, sourceVisited) = try await queryVisits(storage, source("s1"))
        #expect(ids(rows) == ["d2", "d3"])
        #expect(sourceVisited == 2, "the declared index is restored; visited \(sourceVisited)")
    }

    /// Opening again at the current version skips the ladder and still
    /// registers a newly declared index.
    @Test func reopenAtCurrentVersionRegistersNewIndex() async throws {
        let storage = try await docsStore(indices: [])
        try await openDocs(storage, indices: [sourceIndex])
        let (rows, visited) = try await queryVisits(storage, source("s1"))
        #expect(ids(rows) == ["d2", "d3"])
        #expect(visited == 2)
    }
}
