// TableNameRegistrationTests+MigrationNames.swift
// TableNameRegistrationTests: C2 R7-R9 migration names, the C2 ladder case and the C2 pass vector.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension TableNameRegistrationTests {

    // MARK: C2 R7-R9: migration operations that carry a column or index name

    /// C2 R7, migrate: an addColumn named `x"y` on t_ok is refused with that
    /// exact name. The stored version stays at 1 and t_ok keeps its columns.
    @Test("C2 R7 migrate refuses an addColumn named x\"y and keeps the stored version at 1")
    func refusesAddColumnWithQuote() async throws {
        let url = PersistenceScratchDirectory.url("c2-r7.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: SchemaDeclaration(
            kitID: "RegC2R7", version: 1, tables: [table("t_ok", columns: ["c_1"])]))
        let before = try columnNames(of: "t_ok", at: url)
        let v2 = SchemaDeclaration(kitID: "RegC2R7", version: 2, tables: [table("t_ok", columns: ["c_1"])], migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: [
                .addColumn(table: "t_ok", column: .text("x\"y", nullable: true)),
            ]),
        ])
        await expectRefused(named: "x\"y") { try await storage.migrate(to: v2) }
        #expect(try await storage.currentSchemaVersion() == 1)
        #expect(try columnNames(of: "t_ok", at: url) == before)
        await storage.close()
    }

    /// C2 R8, migrate: a renameColumn from `c_1` to `new-name` is refused with
    /// the target name. The source name is valid and is not the one reported.
    @Test("C2 R8 migrate refuses a renameColumn to new-name and keeps the stored version at 1")
    func refusesRenameToHyphenatedColumn() async throws {
        let url = PersistenceScratchDirectory.url("c2-r8.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: SchemaDeclaration(
            kitID: "RegC2R8", version: 1, tables: [table("t_ok", columns: ["c_1"])]))
        let before = try columnNames(of: "t_ok", at: url)
        let v2 = SchemaDeclaration(kitID: "RegC2R8", version: 2, tables: [table("t_ok", columns: ["c_1"])], migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: [
                .renameColumn(table: "t_ok", from: "c_1", to: "new-name"),
            ]),
        ])
        await expectRefused(named: "new-name") { try await storage.migrate(to: v2) }
        #expect(try await storage.currentSchemaVersion() == 1)
        #expect(try columnNames(of: "t_ok", at: url) == before)
        await storage.close()
    }

    /// C2 R9, migrate: a dropIndex named `idx;drop` is refused with that exact
    /// name. The stored version stays at 1 and the table list is unchanged.
    @Test("C2 R9 migrate refuses a dropIndex named idx;drop and keeps the stored version at 1")
    func refusesDropIndexWithSemicolon() async throws {
        let url = PersistenceScratchDirectory.url("c2-r9.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: SchemaDeclaration(
            kitID: "RegC2R9", version: 1, tables: [table("t_ok", columns: ["c_1"])]))
        let before = try tableNames(at: url)
        let v2 = SchemaDeclaration(kitID: "RegC2R9", version: 2, tables: [table("t_ok", columns: ["c_1"])], migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: [.dropIndex(name: "idx;drop")]),
        ])
        await expectRefused(named: "idx;drop") { try await storage.migrate(to: v2) }
        #expect(try await storage.currentSchemaVersion() == 1)
        #expect(try tableNames(at: url) == before)
        await storage.close()
    }

    // MARK: C2 replayLadder: a column name in a later hop

    /// A bad column name in the second hop of a replayed ladder is refused before
    /// any hop runs. The valid first hop would add column `a` to `things` if it
    /// ran, so the absence of `a` afterwards shows the refusal came first.
    @Test("C2 replayLadder refuses a bad column in the second hop before the first hop's SQL runs")
    func replayLadderRefusesBadHopColumn() async throws {
        let url = PersistenceScratchDirectory.url("c2-ladder.sqlite")
        let storage = try await openStampedAt20(url)
        let before = try tableNames(at: url)
        let ladder = SchemaDeclaration(kitID: "RegR6", version: 20, tables: [table("things")], migrations: [
            Migration(fromVersion: 10, toVersion: 19, operations: [
                .addColumn(table: "things", column: .text("a", nullable: true)),
            ]),
            Migration(fromVersion: 19, toVersion: 20, operations: [
                .addColumn(table: "things", column: .text("x\"y", nullable: true)),
            ]),
        ])
        await expectRefused(named: "x\"y") { try await storage.replayLadder(schema: ladder, fromVersion: 10) }
        #expect(try columnNames(of: "things", at: url).contains("a") == false,
                "the valid first hop must not run: the refusal comes before any SQL")
        #expect(try tableNames(at: url) == before)
        await storage.close()
    }

    // MARK: C2 pass: reserved-word column and index names register and round-trip

    /// Pass vector: t_ok with columns `c_1`, `_c` and `order` (a reserved word,
    /// so the DDL must quote it), an index on `c_1` and an index on `order`.
    /// Registration succeeds, the table holds exactly those columns, and a row
    /// with a value in `order` reads back through the public rowStore.
    @Test("C2 pass: reserved-word column and index names register and a row round-trips")
    func acceptsReservedWordColumnAndRoundTrips() async throws {
        let url = PersistenceScratchDirectory.url("c2-pass.sqlite")
        let storage = try makeStorage(url)
        let schema = SchemaDeclaration(
            kitID: "RegC2Pass", version: 1,
            tables: [table("t_ok", columns: ["c_1", "_c", "order"])],
            indices: [
                IndexDeclaration(name: "idx_t_ok_c_1", table: "t_ok", columns: ["c_1"]),
                IndexDeclaration(name: "idx_t_ok_order", table: "t_ok", columns: ["order"]),
            ])
        try await storage.open(schema: schema)
        #expect(try columnNames(of: "t_ok", at: url) == ["id", "c_1", "_c", "order"])

        _ = try await storage.rowStore.insert(table: "t_ok", values: [
            "id": .text("row-1"),
            "c_1": .text("one"),
            "_c": .text("two"),
            "order": .text("three"),
        ])
        let rows = try await storage.rowStore.query(
            table: "t_ok", where: .eq(Column(table: "t_ok", name: "id"), .text("row-1")))
        #expect(rows.count == 1)
        #expect(rows.first?["c_1"] == .text("one"))
        #expect(rows.first?["_c"] == .text("two"))
        #expect(rows.first?["order"] == .text("three"))
        await storage.close()
    }
}
