// OpenExistingSQLiteTests+LegacyLayout.swift
// OpenExistingSQLiteTests: registration of the legacy layout, its refusals and a later dropping hop.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension OpenExistingSQLiteTests {

    /// The second store's openExisting succeeds without DDL: the table list is
    /// identical before and after, and a whole-row and a projected read both decode
    /// `body` as text.
    @Test func openExistingRegistersWithoutDDL() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let setup = try makePlaintextSQLiteStorage(url)
        try await setup.open(schema: openExistingLegacySetup(version: 3))
        await setup.close()

        let storage = try makePlaintextSQLiteStorage(url)
        let before = try openExistingTableList(at: url)
        try await storage.openExisting(schema: openExistingLegacySchema(version: 3))
        let after = try openExistingTableList(at: url)
        #expect(after == before, "openExisting must not create, drop or rename a table")

        let rows = try await storage.rowStore.query(table: "legacy", where: nil, orderBy: [], limit: nil, offset: nil)
        #expect(rows.count == 1)
        #expect(rows.first?["body"] == .text("hello legacy"))
        let projected = try await storage.rowStore.query(
            table: "legacy", where: nil, orderBy: [], limit: nil, offset: nil, columns: ["body"])
        #expect(projected.first?["body"] == .text("hello legacy"))
        await storage.close()
    }

    /// The stored ledger version is 2 and the declaration says 3. The refusal names
    /// kit `legacy`, and it changes no table.
    @Test func ledgerBehindDeclaredVersionIsRefused() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let setup = try makePlaintextSQLiteStorage(url)
        try await setup.open(schema: openExistingLegacySetup(version: 2))
        await setup.close()

        let storage = try makePlaintextSQLiteStorage(url)
        let before = try openExistingTableList(at: url)
        let error = await thrownStorageError { try await storage.openExisting(schema: openExistingLegacySchema(version: 3)) }
        #expect(error == StorageError.constraintViolation(detail: "frozen schema requires migration: legacy"))
        #expect(try openExistingTableList(at: url) == before, "a refused openExisting must touch nothing")
        await storage.close()
    }

    /// `missing` is declared but not in the catalog.
    @Test func declaredTableMissingIsIncomplete() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let setup = try makePlaintextSQLiteStorage(url)
        try await setup.open(schema: openExistingLegacySetup(version: 3))
        await setup.close()

        let storage = try makePlaintextSQLiteStorage(url)
        let missing = TableDeclaration(name: "missing", columns: [.text("id")], primaryKey: ["id"])
        let error = await thrownStorageError {
            try await storage.openExisting(schema: openExistingLegacySchema(version: 3, tables: [missing]))
        }
        #expect(error == StorageError.constraintViolation(detail: "frozen schema is incomplete: missing"))
        await storage.close()
    }

    /// `body` is TEXT on disk, and the declaration says integer.
    @Test func declaredColumnTypeDiffersIsIncomplete() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let setup = try makePlaintextSQLiteStorage(url)
        try await setup.open(schema: openExistingLegacySetup(version: 3))
        await setup.close()

        let storage = try makePlaintextSQLiteStorage(url)
        let wrongType = TableDeclaration(name: "legacy", columns: [.text("id"), .int("body")], primaryKey: ["id"])
        let error = await thrownStorageError {
            try await storage.openExisting(schema: openExistingLegacySchema(version: 3, tables: [wrongType]))
        }
        #expect(error == StorageError.constraintViolation(detail: "frozen schema is incomplete: legacy"))
        await storage.close()
    }

    /// Kit `other` is stamped at 3 and declares a different layout for `legacy`,
    /// which kit `legacy` already registered. SQLite refuses it with the conflict
    /// error. PostgreSQL and InMemory do not refuse it, so this case has no
    /// counterpart in their suites.
    @Test func crossKitDifferentLayoutIsRefusedWithTheExistingError() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let setup = try makePlaintextSQLiteStorage(url)
        try await setup.open(schema: openExistingLegacySetup(version: 3))
        try await setup.open(schema: SchemaDeclaration(kitID: "other", version: 3, tables: []))
        await setup.close()

        let storage = try makePlaintextSQLiteStorage(url)
        try await storage.openExisting(schema: openExistingLegacySchema(version: 3))
        let other = SchemaDeclaration(kitID: "other", version: 3, tables: [
            TableDeclaration(name: "legacy", columns: [.text("id")], primaryKey: ["id"]),
        ])
        let error = await thrownStorageError { try await storage.openExisting(schema: other) }
        #expect(error == StorageError.constraintViolation(
            detail: "table legacy has conflicting declarations from legacy and other"))
        await storage.close()
    }

    /// The registered table is found, and a later hop of kit `legacy` at version 4
    /// drops it, after which it is not found.
    @Test func legacyTableIsPresentThenDroppedByALaterHop() async throws {
        let url = PersistenceScratchDirectory.url("estate.sqlite")
        let setup = try makePlaintextSQLiteStorage(url)
        try await setup.open(schema: openExistingLegacySetup(version: 3))
        await setup.close()

        let storage = try makePlaintextSQLiteStorage(url)
        try await storage.openExisting(schema: openExistingLegacySchema(version: 3))
        let present = try await storage.tableExists("legacy")
        #expect(present)

        try await storage.migrate(to: SchemaDeclaration(kitID: "legacy", version: 4, tables: [], migrations: [
            Migration(fromVersion: 3, toVersion: 4, operations: [.dropTable(name: "legacy")]),
        ]))
        let dropped = try await storage.tableExists("legacy")
        #expect(!dropped)
        await storage.close()
    }
}
