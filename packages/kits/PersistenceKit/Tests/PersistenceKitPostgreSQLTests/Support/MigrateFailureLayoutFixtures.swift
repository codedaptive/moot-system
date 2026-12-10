// MigrateFailureLayoutFixtures.swift
//
// The owner's tables and the base, hole and failing layouts
// of PostgreSQLMigrateFailureDeclarationsTests (PostgreSQLMigrateFailureDeclarationsTests.swift).

import Foundation
import PersistenceKit
@testable import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Testing

extension PostgreSQLMigrateFailureDeclarationsTests {
    static let kitID = "PGMigrateOwner"

    /// A fixed UUID the owner writes into `linked.ref_id` and `records.ref_id` in T2,
    /// so a failure message names the same value on every run.
    static let refID = UUID(uuidString: "5E1F0000-0000-4000-8000-000000000001")!

    /// `records` at the base layout: a uuid key and one text column.
    static let baseRecords = TableDeclaration(
        name: "records", columns: [.uuid("id"), .text("name")], primaryKey: ["id"])

    /// `records` after the owner's ADD COLUMN: a nullable uuid `ref_id`.
    static let changedRecords = TableDeclaration(
        name: "records", columns: [.uuid("id"), .text("name"), .uuid("ref_id", nullable: true)],
        primaryKey: ["id"])

    /// `score`: an INT NOT NULL with default 0, so an ADD COLUMN backfills the rows
    /// the table already holds (K-631).
    static let scoreColumn = ColumnDeclaration(
        name: "score", type: .int, nullable: false, defaultValue: .int(0))

    /// `records` at the layout the pinned first hop would reach: `score`, then a
    /// NOT NULL `ref_id` with no default that the hop cannot add to a populated table.
    static let pinnedRecords = TableDeclaration(
        name: "records", columns: [.uuid("id"), .text("name"), scoreColumn, .uuid("ref_id")],
        primaryKey: ["id"])

    /// The final declared target of T2. Only `ref_id` from hop 1 to 2 survives;
    /// `score` and `tag` belong to the failing hop and must not enter its registry.
    static let laterRecords = TableDeclaration(
        name: "records",
        columns: [.uuid("id"), .text("name"), .uuid("ref_id", nullable: true), scoreColumn, .uuid("tag")],
        primaryKey: ["id"])

    /// A table only the T1 migrate declares for the first time.
    static let sideTable = TableDeclaration(
        name: "side_table", columns: [.uuid("id"), .text("note")], primaryKey: ["id"])

    /// `linked`, a table T2 declares for the first time. The first pending hop creates
    /// it, so that hop's commit keeps it.
    static let linkedTable = TableDeclaration(
        name: "linked", columns: [.uuid("id"), .uuid("ref_id", nullable: true)], primaryKey: ["id"])

    /// Version 1 of the owner: `records` at the base layout. The 0 to 1 hop is empty
    /// and gives the ladder a hop below version 1, so stored version 1 is a real
    /// ladder position.
    static func baseLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 1, tables: [baseRecords],
            migrations: [Migration(fromVersion: 0, toVersion: 1, operations: [])])
    }

    /// Version 3 with a hole: no hop starts at 1, and the 0 to 1 hop starts below
    /// it, so a store stamped at 1 is refused (Schema.ladderHasHole).
    static func holeLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 3, tables: [changedRecords, sideTable],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 2, toVersion: 3, operations: [
                    .addColumn(table: "records", column: .uuid("ref_id", nullable: true)),
                ]),
            ])
    }

    /// Version 2 whose only hop fails at its second operation (K-631). It declares
    /// no new table, so the V2 case isolates the hop's own undo.
    static func failingLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 2, tables: [pinnedRecords],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                .addColumn(table: "records", column: scoreColumn),
                .addColumn(table: "records", column: .uuid("ref_id")),
            ])])
    }

    /// Version 2 whose first pending hop fails at its second operation, and which
    /// declares `side_table` for the first time (T1, T1c). The rollback of that hop
    /// must take `side_table` away with it (S-88).
    static func firstHopFailingLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 2, tables: [pinnedRecords, sideTable],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                .addColumn(table: "records", column: scoreColumn),
                .addColumn(table: "records", column: .uuid("ref_id")),
            ])])
    }

    /// Version 3 whose hop 2 to 3 fails (T2). Hop 1 to 2 commits first and adds
    /// `ref_id`. Hop 2 to 3 adds `score`, then `tag`, which cannot be added NOT NULL
    /// with no default to a populated table. `linked` is created with the first
    /// pending hop, so hop 1 to 2 commits it with the migrate.
    static func laterHopFailingLayout() -> SchemaDeclaration {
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
}
