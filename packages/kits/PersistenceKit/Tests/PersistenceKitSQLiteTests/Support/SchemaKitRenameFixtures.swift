// SchemaKitRenameFixtures.swift
// SchemaKitRenameTests setup: the storage, the replay ladder and the declared layouts.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import Testing
import PersistenceKitTestSupport

extension SchemaKitRenameTests {

    func makeStorage() throws -> SQLiteStorage {
        return try SQLiteStorage(configuration: EstateConfiguration(
            estateID: UUID(),
            backend: .sqlite(url: PersistenceScratchDirectory.url("test.sqlite"), busyTimeout: 5.0)
        ))
    }

    /// A three-version ladder under `kitID`. The 2 → 3 step inserts one
    /// probe row, so the probe table's row count is the number of times the
    /// ladder has run on this file.
    func ladder(kitID: String) -> SchemaDeclaration {
        SchemaDeclaration(
            kitID: kitID,
            version: 3,
            tables: [
                TableDeclaration(
                    name: "rename_probe",
                    columns: [.uuid("id"), .text("note")],
                    primaryKey: ["id"]
                )
            ],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 1, toVersion: 2, operations: []),
                Migration(fromVersion: 2, toVersion: 3, operations: [
                    .custom(
                        sqlite: "INSERT INTO \"rename_probe\" (\"id\", \"note\") VALUES ('\(UUID().uuidString)', 'ladder ran')",
                        postgresql: nil),
                ]),
            ]
        )
    }

    func probeRows(_ storage: SQLiteStorage) async throws -> Int {
        try await storage.rowStore.query(table: "rename_probe").count
    }

    /// Thrown inside a transaction block to roll the block back.
    struct RenameRollback: Error {}

    /// The tables every ownership test declares. `drawers` is the table under
    /// test. `nodes` is declared as well, because the inventory snapshot reads
    /// both tables and refuses one with no registration.
    static let baseTables: [TableDeclaration] = [
        TableDeclaration(name: "drawers", columns: [.uuid("id"), .text("name")], primaryKey: ["id"]),
        TableDeclaration(name: "nodes", columns: [.uuid("id"), .text("name")], primaryKey: ["id"]),
    ]

    /// Version 1 of `kitID` with the base layout and no migration steps.
    static func baseLayout(kitID: String) -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 1, tables: baseTables)
    }

    /// `kitID` at `version`, reached from `version - 1` by one ADD COLUMN hop
    /// that gives `drawers` a nullable `ref_id` uuid column. Its `drawers`
    /// layout differs from `baseLayout`, so a kit other than the table's owner
    /// that declares it must be refused.
    static func changedLayout(kitID: String, version: Int) -> SchemaDeclaration {
        SchemaDeclaration(
            kitID: kitID,
            version: version,
            tables: [
                TableDeclaration(
                    name: "drawers",
                    columns: [.uuid("id"), .text("name"), .uuid("ref_id", nullable: true)],
                    primaryKey: ["id"]
                ),
                TableDeclaration(name: "nodes", columns: [.uuid("id"), .text("name")], primaryKey: ["id"]),
            ],
            migrations: [
                Migration(fromVersion: version - 1, toVersion: version, operations: [
                    .addColumn(table: "drawers", column: .uuid("ref_id", nullable: true)),
                ]),
            ]
        )
    }

    /// `kitID` at `version`: the base layout plus an `extra` table with an index
    /// on it, reached from `version - 1` by an empty hop. `migrate(to:)` creates
    /// the table and its index inside the caller's transaction.
    static func addedTableLayout(kitID: String, version: Int) -> SchemaDeclaration {
        SchemaDeclaration(
            kitID: kitID,
            version: version,
            tables: baseTables + [
                TableDeclaration(name: "extra", columns: [.uuid("id"), .text("note")], primaryKey: ["id"]),
            ],
            indices: [IndexDeclaration(name: "extra_note", table: "extra", columns: ["note"])],
            migrations: [Migration(fromVersion: version - 1, toVersion: version, operations: [])]
        )
    }
}
