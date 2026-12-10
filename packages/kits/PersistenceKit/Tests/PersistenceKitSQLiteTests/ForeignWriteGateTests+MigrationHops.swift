// ForeignWriteGateTests+MigrationHops.swift
// ForeignWriteGateTests: migration hops are one transaction level each (SQLite).

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
@testable import PersistenceKitSQLite
@testable import PersistenceKitInMemory
import PersistenceKitTestSupport

extension ForeignWriteGateTests {

    // MARK: - Migration hops are one transaction level each (SQLite)

    /// An owner's `migrate` inside its own block runs each hop as a nested
    /// level: it succeeds, and when the block then fails the hop's column and
    /// version roll back with it.
    @Test("SQLite: an owner's migration hop inside its block nests and rolls back with it")
    func ownerMigrationHopNests() async throws {
        let (storage, _) = try await makeStorage(.sqlite)
        try await storage.open(schema: Self.hopV1)
        await #expect(throws: InjectedFailure.self) {
            try await storage.transaction(isolation: .serializable) { _ in
                try await storage.migrate(to: Self.hopV2(failing: false))
                throw InjectedFailure()
            }
        }
        #expect(try await storage.currentSchemaVersion(for: "ForeignWriteGateHop") == 1, "the hop's version rolled back")
        #expect(await hasExtraColumn(storage) == false, "the hop's column rolled back")
    }

    /// A hop whose second operation fails leaves neither its first
    /// operation nor its version, at top level and inside a block that
    /// catches the failure and commits (the block's own row commits).
    @Test("SQLite: a failing migration hop is undone whole, at top level and inside a committing block")
    func failingMigrationHopIsUndoneWhole() async throws {
        let (storage, _) = try await makeStorage(.sqlite)
        try await storage.open(schema: Self.hopV1)
        await #expect(throws: StorageError.self) { try await storage.migrate(to: Self.hopV2(failing: true)) }
        #expect(try await storage.currentSchemaVersion(for: "ForeignWriteGateHop") == 1)
        #expect(await hasExtraColumn(storage) == false, "a failed top-level hop must leave no column")
        let outerID = UUID()
        try await storage.transaction(isolation: .serializable) { txn in
            _ = try await txn.rowStore.insert(table: "items", values: ["id": .uuid(outerID), "val": .text("outer")])
            do {
                try await storage.migrate(to: Self.hopV2(failing: true))
                Issue.record("the failing hop must throw")
            } catch StorageError.migrationFailed {
            }
        }
        #expect(try await val(storage, outerID) == "outer", "the block's own row commits")
        #expect(try await storage.currentSchemaVersion(for: "ForeignWriteGateHop") == 1)
        #expect(await hasExtraColumn(storage) == false, "a failed hop inside a block must leave no column")
    }

    /// A ladder replay whose hop fails partway is undone whole: at top level,
    /// and inside a block that catches the failure and commits.
    @Test("SQLite: a failing ladder replay is undone whole, at top level and inside a committing block")
    func failingLadderReplayIsUndoneWhole() async throws {
        let (storage, _) = try await makeStorage(.sqlite)
        let sqlite = try #require(storage as? SQLiteStorage)
        try await storage.open(schema: Self.hopV1)
        await #expect(throws: StorageError.self) {
            try await sqlite.replayLadder(schema: Self.hopV2(failing: true), fromVersion: 1)
        }
        #expect(await hasExtraColumn(storage) == false, "a failed top-level replay must leave no column")
        let outerID = UUID()
        try await storage.transaction(isolation: .serializable) { txn in
            _ = try await txn.rowStore.insert(table: "items", values: ["id": .uuid(outerID), "val": .text("outer")])
            do {
                try await sqlite.replayLadder(schema: Self.hopV2(failing: true), fromVersion: 1)
                Issue.record("the failing replay must throw")
            } catch StorageError.migrationFailed {
            }
        }
        #expect(try await val(storage, outerID) == "outer", "the block's own row commits")
        #expect(await hasExtraColumn(storage) == false, "a failed replay inside a block must leave no column")
    }
}
