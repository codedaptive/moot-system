// MigrateFailureDeclarationsLayoutFixtures.swift
// MigrateFailureDeclarationsSQLiteTests setup: the owner's schema layouts for V1 to V5, T1 and T2.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    /// Version 1 of the owner: `records` at the base layout. The 0 → 1 hop is
    /// empty and gives the ladder a hop below version 1, so the stored version 1
    /// is a real ladder position.
    static func baseLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 1, tables: [baseRecords],
            migrations: [Migration(fromVersion: 0, toVersion: 1, operations: [])])
    }

    /// Version 3 with a hole: no hop starts at 1, and the 0 → 1 hop starts below
    /// it, so a store stamped at 1 is refused. The declaration changes `records`
    /// and adds `side_table`.
    static func holeLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 3, tables: [changedRecords, sideTable],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 2, toVersion: 3, operations: [
                    .addColumn(table: "records", column: .uuid("ref_id", nullable: true)),
                ]),
            ])
    }

    /// Version 2 whose only hop fails. The ADD COLUMN runs first, then the custom
    /// statement names a table that does not exist. The hop's savepoint is
    /// expected to undo the column.
    static func failingLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 2, tables: [changedRecords],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                .addColumn(table: "records", column: .uuid("ref_id", nullable: true)),
                .custom(sqlite: "INSERT INTO no_such_table VALUES (1)", postgresql: nil),
            ])])
    }

    /// Version 2 whose first pending hop fails at its second operation (T1, T1c).
    /// The hop adds `score`, which backfills, then `ref_id`, which cannot be added
    /// NOT NULL with no default. The migrate declares `side_table` as well, which
    /// it creates inside the hop's transaction (S-88), so the failed hop must take
    /// it away.
    static func firstHopFailingLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 2, tables: [pinnedRecords, sideTable],
            migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: []),
                Migration(fromVersion: 1, toVersion: 2, operations: [
                    .addColumn(table: "records", column: scoreColumn),
                    .addColumn(table: "records", column: .uuid("ref_id")),
                ]),
            ])
    }

    /// Version 3 whose hop 2 to 3 fails (T2, T2c). Hop 1 to 2 commits first and adds
    /// `ref_id`. Hop 2 to 3 adds `score`, then `tag`, which cannot be added NOT NULL
    /// with no default. `linked` is a new table, created inside the first pending
    /// hop's transaction (S-88), so hop 1 to 2 commits it with the migrate.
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

    /// Version 2 with a hop that succeeds. V5's owner migrates to this layout
    /// inside its transaction.
    static func succeedingLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 2, tables: [changedRecords],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                .addColumn(table: "records", column: .uuid("ref_id", nullable: true)),
            ])])
    }

    /// Version 2 as the second task declares it in V5: no migration steps, so
    /// openExisting only checks the stored version and the declared columns.
    static func reopenedLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 2, tables: [reopenedRecords])
    }
}
