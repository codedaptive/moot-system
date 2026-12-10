// KitIDValidationLayoutFixtures.swift
// SQLiteKitIDValidationTests setup: the declarations each case registers and the registration routes.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension SQLiteKitIDValidationTests {

    /// The probe that closes each registration case: a valid kit declaring the narrow layout.
    static func probeLayout() -> SchemaDeclaration {
        SchemaDeclaration(kitID: "ProbeKit", version: 1, tables: [refusedNarrow])
    }

    /// `kitID` at version 1 with the base `drawers` layout.
    static func baseLayout(_ kitID: String) -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 1, tables: [drawersBase])
    }

    /// `kitID` at version 2: the changed `drawers` layout, reached by one ADD COLUMN hop.
    static func changedLayout(_ kitID: String) -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 2, tables: [drawersChanged], migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: [
                .addColumn(table: "drawers", column: .uuid("ref_id", nullable: true)),
            ]),
        ])
    }

    /// `kitID`'s version-3 ladder. Its 2 to 3 step inserts one `rename_probe` row, so the
    /// row count is the number of times the ladder has run.
    static func ladder(_ kitID: String, extra: [TableDeclaration]) -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 3, tables: [renameProbe] + extra, migrations: [
            Migration(fromVersion: 0, toVersion: 1, operations: []),
            Migration(fromVersion: 1, toVersion: 2, operations: []),
            Migration(fromVersion: 2, toVersion: 3, operations: [
                .custom(
                    sqlite: "INSERT INTO \"rename_probe\" (\"id\", \"note\") VALUES ('\(UUID().uuidString)', 'ladder ran')",
                    postgresql: nil),
            ]),
        ])
    }

    /// A one-table declaration whose table name is unique to `index`.
    static func validTable(_ index: Int) -> TableDeclaration {
        TableDeclaration(name: "kit_id_probe_\(index)", columns: [.uuid("id"), .text("note")], primaryKey: ["id"])
    }

    /// The registration routes into SQLite. Each takes a declaration and must refuse an invalid kit ID.
    enum Route: CaseIterable {
        case opening, openingExisting, migrating, replayingLadder

        /// Runs the route with `schema`. `replayingLadder` replays the hops from version 2.
        func run(_ storage: SQLiteStorage, _ schema: SchemaDeclaration) async throws {
            switch self {
            case .opening: try await storage.open(schema: schema)
            case .openingExisting: try await storage.openExisting(schema: schema)
            case .migrating: try await storage.migrate(to: schema)
            case .replayingLadder: try await storage.replayLadder(schema: schema, fromVersion: 2)
            }
        }
    }

    /// The declaration each route would accept for `kitID` if the ID were valid. openExisting takes version 0
    /// with no tables, the ledger reading of an unknown ID, so nothing can be missing or mismatched. The other
    /// routes declare `kit_id_refused_probe` at version 1.
    static func acceptable(_ route: Route, kitID: String) -> SchemaDeclaration {
        switch route {
        case .openingExisting:
            return SchemaDeclaration(kitID: kitID, version: 0, tables: [])
        case .opening, .migrating, .replayingLadder:
            return SchemaDeclaration(kitID: kitID, version: 1, tables: [refusedWide])
        }
    }
}
