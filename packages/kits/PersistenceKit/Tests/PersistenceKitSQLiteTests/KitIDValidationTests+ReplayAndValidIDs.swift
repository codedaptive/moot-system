// KitIDValidationTests+ReplayAndValidIDs.swift
// SQLiteKitIDValidationTests: the replay refusal, SQL identifier order and the valid kit IDs.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension SQLiteKitIDValidationTests {

    // MARK: - Replay

    /// The replay route refuses an invalid kit ID before it runs any hop, so the probe table keeps its one
    /// row and the ledger keeps its rows. The replay's declared table is not registered.
    @Test func sqliteKitIDReplayRejectsInvalidWithoutMutation() async throws {
        let url = PersistenceScratchDirectory.url("kit-id-replay.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: Self.ladder("OldKit", extra: []))
        #expect(try await storage.rowStore.query(table: "rename_probe", where: nil).count == 1)

        let tables = ["rename_probe", "replay_probe"]
        for kitID in Self.invalidKitIDs {
            let kits = ["OldKit", kitID]
            let schema = Self.ladder(kitID, extra: [Self.replayProbe])
            let before = await facts(storage, kits: kits, tables: tables, physical: { "n/a" })
            let label = "replay under kit ID \(kitID.debugDescription)"
            await Self.expectConstraintViolation(label) {
                try await storage.replayLadder(schema: schema, fromVersion: 2)
            }
            let after = await facts(storage, kits: kits, tables: tables, physical: { "n/a" })
            let diff = Self.changes(before, after)
            #expect(diff.isEmpty, "\(label) changed state: \(diff)")
        }

        // A refused replay that registered replay_probe would make this narrower layout conflict.
        try await storage.migrate(to: SchemaDeclaration(kitID: "ProbeKit", version: 1, tables: [Self.replayProbeNarrow]))
        await storage.close()
    }

    // MARK: - SQL identifier order

    /// For every route, an invalid kit ID with an invalid table name (or migration name) is reported by that
    /// name, as the SQL walk runs before the kit ID check.
    @Test func sqliteKitIDSQLIdentifierFailurePrecedesInvalidID() async throws {
        let storage = try makeStorage(PersistenceScratchDirectory.url("kit-id-order.sqlite"))
        for kitID in Self.invalidKitIDs {
            let tableFailure = SchemaDeclaration(kitID: kitID, version: 1, tables: [
                TableDeclaration(name: "a\"b", columns: [.text("id")], primaryKey: ["id"]),
            ])
            let migrationFailure = SchemaDeclaration(kitID: kitID, version: 2, tables: [], migrations: [
                Migration(fromVersion: 1, toVersion: 2, operations: [.dropTable(name: "a b")]),
            ])
            for route in Route.allCases {
                let label = "\(route) with kit ID \(kitID.debugDescription)"
                await Self.expectInvalidIdentifier("\(label), table a\"b", named: "a\"b") {
                    try await route.run(storage, tableFailure)
                }
                await Self.expectInvalidIdentifier("\(label), migration a b", named: "a b") {
                    try await route.run(storage, migrationFailure)
                }
            }
        }
        await storage.close()
    }

    // MARK: - Valid IDs

    /// Every valid kit ID registers through open, openExisting and migrate, reads its version, and takes part in
    /// a rename: a renamed row keeps its version, a move back restores it, an absent old ID reads noRow, and a
    /// present target reads conflict.
    @Test func sqliteKitIDPrintableASCIIRegistrationAndRename() async throws {
        let storage = try makeStorage(PersistenceScratchDirectory.url("kit-id-valid.sqlite"))
        try await storage.open(schema: SchemaDeclaration(kitID: "Bystander", version: 7, tables: []))

        for (index, kitID) in Self.validKitIDs.enumerated() {
            let schema = SchemaDeclaration(kitID: kitID, version: 1, tables: [Self.validTable(index)])
            try await storage.open(schema: schema)
            try await storage.openExisting(schema: schema)
            try await storage.migrate(to: schema)
            #expect(try await storage.schemaLedgerVersion(for: kitID) == .version(1),
                    "\(kitID.debugDescription) must read version 1")

            let moved = "moved_\(index)"
            #expect(try await storage.renameSchemaKit(from: kitID, to: moved) == .renamed(version: 1))
            #expect(try await storage.currentSchemaVersion(for: kitID) == 0)
            #expect(try await storage.renameSchemaKit(from: moved, to: kitID) == .renamed(version: 1))
            #expect(try await storage.schemaLedgerVersion(for: kitID) == .version(1))
            #expect(try await storage.renameSchemaKit(from: "NoSuchKit_\(index)", to: kitID) == .noRow)
            #expect(try await storage.renameSchemaKit(from: "Bystander", to: kitID)
                    == .conflict(oldVersion: 7, newVersion: 1))
        }
        await storage.close()
    }
}
