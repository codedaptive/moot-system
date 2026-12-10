// MigrateFailureDeclarationsNotesLayoutFixtures.swift
// MigrateFailureDeclarationsSQLiteTests setup: the P1 to P5 notes table, kits and replay ladders.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    /// `notes` for P1 to P5: a UUID key and one text column.
    static let notesTable = TableDeclaration(
        name: "notes", columns: [.uuid("id"), .text("body")], primaryKey: ["id"])

    /// A `notes` layout no P-vector declares. While the registry holds `notesTable`,
    /// a kit declaring this layout is refused; once no entry for `notes` is left, the
    /// same declaration is accepted.
    static let otherNotesTable = TableDeclaration(
        name: "notes", columns: [.uuid("id"), .text("title")], primaryKey: ["id"])

    /// The kit that owns `notes` in P1 to P5.
    static let notesOwnerID = "ReplayOwner"

    /// The kit whose replay drops `notes` without declaring it (P2).
    static let notesDropKitID = "ReplayDropKit"

    /// The kit that probes the registry for `notes` in P1 to P5.
    static let notesProbeKitID = "ReplayProbe"

    /// The column names of `notes` in declaration order, read from the file on disk.
    static let notesColumns = "SELECT name FROM pragma_table_info('notes') ORDER BY cid"

    /// The owner at version 1: `notes` at `notesTable`, with no hop.
    static func notesOpenLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: notesOwnerID, version: 1, tables: [notesTable])
    }

    /// A ladder whose hop 1 to 2 drops `notes` and declares no table. From version 1,
    /// `replayLadder` replays only that hop, because the 0 to 1 hop starts below it.
    /// The owner replays it in P1 and P5; another kit replays it in P2.
    static func notesDropLayout(kitID: String) -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 2, tables: [],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 1, toVersion: 2, operations: [.dropTable(name: "notes")]),
            ])
    }

    /// The owner's ladder for P3: hop 1 to 2 drops `notes`, and hop 2 to 3 declares it
    /// again at the same layout.
    static func notesRedeclaredLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: notesOwnerID, version: 3, tables: [notesTable],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 1, toVersion: 2, operations: [.dropTable(name: "notes")]),
                Migration(fromVersion: 2, toVersion: 3, operations: [.createTable(notesTable)]),
            ])
    }

    /// The owner's ladder for P4 and P4c: hop 1 to 2 drops `notes`, and hop 2 to 3
    /// fails. The replay runs as one transaction, so the drop must not survive the
    /// failure.
    static func notesFailingDropLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: notesOwnerID, version: 3, tables: [],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 1, toVersion: 2, operations: [.dropTable(name: "notes")]),
                Migration(fromVersion: 2, toVersion: 3, operations: [
                    .custom(sqlite: "INSERT INTO no_such_table VALUES (1)", postgresql: nil),
                ]),
            ])
    }
}
