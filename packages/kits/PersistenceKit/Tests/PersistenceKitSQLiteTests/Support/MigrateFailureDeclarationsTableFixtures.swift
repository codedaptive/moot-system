// MigrateFailureDeclarationsTableFixtures.swift
// MigrateFailureDeclarationsSQLiteTests setup: the kit ID, catalog queries and table declarations.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    static let kitID = "MigrateOwner"
    static let tableList = "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name"
    static let recordsColumns = "SELECT name FROM pragma_table_info('records') ORDER BY cid"

    /// A fixed UUID the owner writes into `ref_id` in T2 and T2c, so a failure
    /// message names the same value on every run.
    static let refID = UUID(uuidString: "5E1F0000-0000-4000-8000-000000000001")!

    /// `records` at the base layout: a uuid key and one text column.
    static let baseRecords = TableDeclaration(
        name: "records", columns: [.uuid("id"), .text("name")], primaryKey: ["id"])

    /// `records` after the owner's ADD COLUMN: a nullable uuid `ref_id`.
    static let changedRecords = TableDeclaration(
        name: "records", columns: [.uuid("id"), .text("name"), .uuid("ref_id", nullable: true)],
        primaryKey: ["id"])

    /// `records` as the second task declares it in V5. `ref_id` is NOT NULL here
    /// where the owner's migrate declares it nullable, so the layout differs from
    /// both the base layout and the owner's. openExisting checks column names and
    /// types only, so the physical table during the owner's transaction (which
    /// has `ref_id`) satisfies it.
    static let reopenedRecords = TableDeclaration(
        name: "records", columns: [.uuid("id"), .text("name"), .uuid("ref_id")], primaryKey: ["id"])

    /// A table only the hole migrate and the first-hop migrate declare.
    static let sideTable = TableDeclaration(
        name: "side_table", columns: [.uuid("id"), .text("note")], primaryKey: ["id"])

    /// `score`: an INTEGER NOT NULL with default 0, so an ADD COLUMN can backfill
    /// the rows a table already holds (pinned first-hop operation, K-631).
    static let scoreColumn = ColumnDeclaration(
        name: "score", type: .int, nullable: false, defaultValue: .int(0))

    /// `records` at the layout the pinned first hop would reach: `score`, then a
    /// NOT NULL `ref_id` with no default that the hop cannot add (K-631).
    static let pinnedRecords = TableDeclaration(
        name: "records", columns: [.uuid("id"), .text("name"), scoreColumn, .uuid("ref_id")],
        primaryKey: ["id"])

    /// The final declared target of T2 and T2c, including `score` and `tag` from
    /// hop 2 to 3. That hop fails, so only `ref_id` from hop 1 to 2 survives.
    static let laterRecords = TableDeclaration(
        name: "records",
        columns: [.uuid("id"), .text("name"), .uuid("ref_id", nullable: true), scoreColumn, .uuid("tag")],
        primaryKey: ["id"])

    /// `linked`, a table T2 and T2c declare for the first time. It is created
    /// inside the first pending hop's transaction, so that hop's commit keeps it.
    static let linkedTable = TableDeclaration(
        name: "linked", columns: [.uuid("id"), .uuid("ref_id", nullable: true)], primaryKey: ["id"])

    /// A `linked` layout another kit declares in T2 and T2c. It differs from
    /// `linkedTable`, so the migrate must refuse it while the owner's layout is
    /// registered.
    static let otherLinked = TableDeclaration(
        name: "linked", columns: [.uuid("id"), .text("note")], primaryKey: ["id"])
}
