// MigrateFailureDeclarationsDropLayoutFixtures.swift
// MigrateFailureDeclarationsSQLiteTests setup: the D1 to D3 and R1 kits and their DROP ladders.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    /// The kit that drops `records` in D1 and D2. It declares no table of its own,
    /// so every registry entry its migrates can touch belongs to another kit.
    static let dropKitID = "DropKit"

    /// The kit that declares `records` after MigrateOwner's own DROP in D3.
    static let reclaimKitID = "ReclaimKit"

    /// DropKit's ladder for D1: hop 1 to 2 commits a DROP of `records`, and hop 2 to 3
    /// fails. The DROP is not owner-checked, so the committed hop removes the table
    /// from disk. The registry must keep MigrateOwner's declaration through both hops.
    static func foreignDropFailingLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: dropKitID, version: 3, tables: [],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 1, toVersion: 2, operations: [.dropTable(name: "records")]),
                Migration(fromVersion: 2, toVersion: 3, operations: [
                    .custom(sqlite: "INSERT INTO no_such_table VALUES (1)", postgresql: nil),
                ]),
            ])
    }

    /// DropKit's version 2 for D2: the same hop 1 to 2. It is historical by the time
    /// the kit reopens at version 2, so no hop is pending.
    static func historicalDropLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: dropKitID, version: 2, tables: [],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 1, toVersion: 2, operations: [.dropTable(name: "records")]),
            ])
    }

    /// MigrateOwner's ladder for R1: hop 1 to 2 drops `records`, and hop 2 to 3
    /// declares it again at the changed layout. Hop 2 to 3 runs on a table that hop
    /// 1 to 2 dropped, so the re-declaration is created by `.createTable` in that hop.
    static func redeclaredLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 3, tables: [changedRecords],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 1, toVersion: 2, operations: [.dropTable(name: "records")]),
                Migration(fromVersion: 2, toVersion: 3, operations: [.createTable(changedRecords)]),
            ])
    }

    /// The R1c ladder: the same re-declaration as `redeclaredLayout`, then hop 3 to 4
    /// fails. The committed hops must keep the re-declared layout.
    static func redeclaredFailingLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 4, tables: [changedRecords],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 1, toVersion: 2, operations: [.dropTable(name: "records")]),
                Migration(fromVersion: 2, toVersion: 3, operations: [.createTable(changedRecords)]),
                Migration(fromVersion: 3, toVersion: 4, operations: [
                    .custom(sqlite: "INSERT INTO no_such_table VALUES (1)", postgresql: nil),
                ]),
            ])
    }
}
