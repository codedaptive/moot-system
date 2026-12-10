// MigrateCacheSchemaFixtures.swift
// MigrateCacheTests setup: the cache configuration and the schema versions the tests migrate through.

import Testing
import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport

extension MigrateCacheTests {

    static let cacheConfig = EstateCacheConfig(
        enabled: true, ceilingBytes: 1_000_000, sensitivityThreshold: 2
    )

    /// The `things` table at version 2 and later: `legacy` is gone.
    static let thingsWithoutLegacy: [TableDeclaration] = [
        TableDeclaration(
            name: "things",
            columns: [.uuid("id"), .text("name", nullable: true)],
            primaryKey: ["id"]
        )
    ]

    /// Version 1: `things` carries `legacy`, the column version 2 drops.
    static let v1 = SchemaDeclaration(
        kitID: "MigrateCache",
        version: 1,
        tables: [
            TableDeclaration(
                name: "things",
                columns: [.uuid("id"), .text("name", nullable: true), .text("legacy", nullable: true)],
                primaryKey: ["id"]
            )
        ]
    )

    /// Version 2: the 1 to 2 hop drops `legacy` with DROP COLUMN.
    static let v2 = SchemaDeclaration(
        kitID: "MigrateCache",
        version: 2,
        tables: thingsWithoutLegacy,
        migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: [
                .dropColumn(table: "things", columnName: "legacy"),
            ])
        ]
    )

    /// Version 3 for the failure test. The 1 to 2 hop drops `legacy` and commits. The
    /// 2 to 3 hop adds a column to `no_such_table`, which does not exist, so it fails.
    static let v3Failing = SchemaDeclaration(
        kitID: "MigrateCache",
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

    /// The inventory fixture at version 1: `drawers` and `nodes` both carry `legacy`.
    /// The inventory snapshot reads exactly these two tables.
    static let inventoryV1 = SchemaDeclaration(
        kitID: "MigrateCacheInventory", version: 1,
        tables: ["drawers", "nodes"].map {
            TableDeclaration(name: $0, columns: [.uuid("id"), .text("name"), .text("legacy")], primaryKey: ["id"])
        }
    )

    /// The inventory fixture at version 2: each table drops `legacy` with DROP COLUMN.
    static let inventoryV2 = SchemaDeclaration(
        kitID: inventoryV1.kitID, version: 2,
        tables: ["drawers", "nodes"].map {
            TableDeclaration(name: $0, columns: [.uuid("id"), .text("name")], primaryKey: ["id"])
        },
        migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
            .dropColumn(table: "drawers", columnName: "legacy"),
            .dropColumn(table: "nodes", columnName: "legacy"),
        ])]
    )
}
