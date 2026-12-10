// OpenExistingLegacyFixtures.swift
// OpenExistingSQLiteTests setup: the legacy table, its raw setup ladder and its declaration.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

/// `legacy(id text, body text)`: the declaration the second store registers.
let openExistingLegacyTable = TableDeclaration(
    name: "legacy", columns: [.text("id"), .text("body")], primaryKey: ["id"])

let openExistingCreateLegacy = "CREATE TABLE legacy (id TEXT PRIMARY KEY, body TEXT)"
let openExistingSeedLegacy = "INSERT INTO legacy (id, body) VALUES ('row-1', 'hello legacy')"

/// The raw setup under kit `legacy` at `version` (2 or 3). The hops are raw SQL,
/// so the setup store declares no table. Hops past `version` are left out.
func openExistingLegacySetup(version: Int) -> SchemaDeclaration {
    let hops = [
        Migration(fromVersion: 0, toVersion: 1, operations: [
            .custom(sqlite: openExistingCreateLegacy, postgresql: openExistingCreateLegacy),
        ]),
        Migration(fromVersion: 1, toVersion: 2, operations: [
            .custom(sqlite: openExistingSeedLegacy, postgresql: openExistingSeedLegacy),
        ]),
        Migration(fromVersion: 2, toVersion: 3, operations: []),
    ]
    return SchemaDeclaration(
        kitID: "legacy", version: version, tables: [],
        migrations: hops.filter { $0.toVersion <= version })
}

/// The declaration a second store registers for kit `legacy` at `version`.
func openExistingLegacySchema(version: Int, tables: [TableDeclaration] = [openExistingLegacyTable]) -> SchemaDeclaration {
    SchemaDeclaration(kitID: "legacy", version: version, tables: tables)
}
