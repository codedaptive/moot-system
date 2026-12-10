// KitIDValidationTests.swift
//
// The kit ID rule (S-115) on SQLite. A kit ID must be non-empty printable ASCII,
// bytes 0x21 through 0x7E inclusive. Every registration route (open, openExisting,
// migrate, replayLadder) and both inputs of renameSchemaKit refuse any other ID
// with StorageError.constraintViolation, before the ledger, DDL, a row, a
// declaration or a table owner changes. The SQL identifier walk runs first (I-21),
// so a combined invalid table name is reported by name.
//
// Each registration case gives every route a declaration it would accept if the ID
// were valid. This isolates kit-ID validation from version and completeness
// mismatches, which also report constraintViolation.
//
// What a refusal must leave unchanged: each kit's ledger reading, whether the
// database holds no tables, each table's existence and complete typed row values, its
// physical columns (read on a raw read-only connection), and the probe/drawers
// notifications. A sentinel proves each observed feed is live. A registration could
// declare a table without writing a row, so
// each registration case ends with a probe: a kit declaring the probe table with a
// different layout is accepted only when no other layout was registered for it.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

@Suite(.timeLimit(.minutes(1)), .persistenceScratchDirectory)
struct SQLiteKitIDValidationTests {

    // MARK: - Registration on a fresh estate

    /// On a fresh estate every route refuses every invalid kit ID with constraintViolation and leaves the
    /// facts as they were. Each route is given a declaration it would accept for a valid ID. The routes run
    /// in turn on one store, so a refusal that wrote anything would show before the next route runs.
    @Test func sqliteKitIDRegistrationRejectsInvalidWithoutMutation() async throws {
        let url = PersistenceScratchDirectory.url("kit-id-fresh.sqlite")
        let storage = try makeStorage(url)
        let stream = storage.observer.observe(table: "kit_id_refused_probe", events: [.insert, .update, .delete])

        for kitID in Self.invalidKitIDs {
            for route in Route.allCases {
                let label = "\(route) with kit ID \(kitID.debugDescription)"
                let before = await snapshot(storage, url, kits: [kitID], tables: Self.refusedTables)
                await Self.expectConstraintViolation(label) {
                    try await route.run(storage, Self.acceptable(route, kitID: kitID))
                }
                let after = await snapshot(storage, url, kits: [kitID], tables: Self.refusedTables)
                let diff = Self.changes(before, after)
                #expect(diff.isEmpty, "\(label) changed state: \(diff)")
            }
        }

        try await storage.migrate(to: Self.probeLayout())
        try await expectSentinelFirst(storage, stream)
        await storage.close()
    }

    // MARK: - Registration on a populated estate

    /// On a populated estate every route refuses every invalid kit ID with constraintViolation and leaves the
    /// ledger rows, the `drawers` rows and physical columns, and the probe table as they were.
    @Test func sqliteKitIDPopulatedRegistrationRefusalPreservesState() async throws {
        let url = PersistenceScratchDirectory.url("kit-id-populated.sqlite")
        let storage = try makeStorage(url)
        try await populate(storage)
        let stream = storage.observer.observe(table: "kit_id_refused_probe", events: [.insert, .update, .delete])

        for kitID in Self.invalidKitIDs {
            let kits = Self.populatedKits + [kitID]
            for route in Route.allCases {
                let label = "\(route) with kit ID \(kitID.debugDescription)"
                let before = await snapshot(storage, url, kits: kits, tables: Self.refusedTables)
                await Self.expectConstraintViolation(label) {
                    try await route.run(storage, Self.acceptable(route, kitID: kitID))
                }
                let after = await snapshot(storage, url, kits: kits, tables: Self.refusedTables)
                let diff = Self.changes(before, after)
                #expect(diff.isEmpty, "\(label) changed state: \(diff)")
            }
        }

        try await storage.migrate(to: Self.probeLayout())
        try await expectSentinelFirst(storage, stream)
        await storage.close()
    }

    // MARK: - Rename

    /// Both inputs of renameSchemaKit are refused for every invalid kit ID, on a fresh estate and on a
    /// populated one. Each refused pair leaves the ledger, the table and its physical columns unchanged.
    /// A refusal must not come out as noRow or conflict, which is what an unchecked ID would give.
    /// Each phase subscribes before its refusals and ends with a known sentinel, which must be
    /// the feed's first change.
    @Test func sqliteKitIDRenameRejectsInvalidWithoutMutation() async throws {
        let freshURL = PersistenceScratchDirectory.url("kit-id-rename-fresh.sqlite")
        let fresh = try makeStorage(freshURL)
        let freshStream = fresh.observer.observe(table: "drawers", events: [.insert, .update, .delete])
        for kitID in Self.invalidKitIDs {
            await expectRenamesRefused(fresh, freshURL, pairs: [(kitID, "NewKit"), ("OldKit", kitID), (kitID, kitID)])
        }
        // Only after every fresh-state refusal, create the table for the feed's live sentinel.
        try await fresh.open(schema: Self.baseLayout("OldKit"))
        try await expectSentinelFirst(fresh, freshStream, table: "drawers", extraValues: ["name": .text("fresh sentinel")])
        await fresh.close()

        let url = PersistenceScratchDirectory.url("kit-id-rename-populated.sqlite")
        let storage = try makeStorage(url)
        try await populate(storage)
        let stream = storage.observer.observe(table: "drawers", events: [.insert, .update, .delete])
        for kitID in Self.invalidKitIDs {
            await expectRenamesRefused(storage, url, pairs: [
                (kitID, "FreshNew"), ("OldKit", kitID), (kitID, kitID), (kitID, "NewKit"), ("NoSuchKit", kitID),
            ])
        }
        try await expectSentinelFirst(storage, stream, table: "drawers", extraValues: ["name": .text("populated sentinel")])
        await storage.close()
    }

    /// A refused rename moves no ownership. OldKit still owns `drawers`, so its changed layout is accepted.
    /// A rename that moved ownership to the invalid ID would refuse it. The subscribed feed must deliver
    /// the subsequent sentinel first, proving that the refused rename emitted no drawer change.
    @Test func sqliteKitIDInvalidRenamePreservesOwnership() async throws {
        for kitID in Self.invalidKitIDs {
            let url = PersistenceScratchDirectory.url("kit-id-owner.sqlite")
            let storage = try makeStorage(url)
            try await storage.migrate(to: Self.baseLayout("OldKit"))
            let stream = storage.observer.observe(table: "drawers", events: [.insert, .update, .delete])
            let kits = ["OldKit", kitID]
            let before = await snapshot(storage, url, kits: kits, tables: ["drawers"])
            let label = "rename OldKit to \(kitID.debugDescription)"
            await Self.expectConstraintViolation(label) {
                _ = try await storage.renameSchemaKit(from: "OldKit", to: kitID)
            }
            let after = await snapshot(storage, url, kits: kits, tables: ["drawers"])
            let diff = Self.changes(before, after)
            #expect(diff.isEmpty, "\(label) changed state: \(diff)")
            try await expectSentinelFirst(storage, stream, table: "drawers", extraValues: ["name": .text("ownership sentinel")])

            await Self.expectAccepted("OldKit migrates drawers after \(label)") {
                try await storage.migrate(to: Self.changedLayout("OldKit"))
            }
            #expect(try await storage.currentSchemaVersion(for: "OldKit") == 2)
            await storage.close()
        }
    }
}
