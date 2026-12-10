// TableNameRegistrationTests.swift
//
// R-85 registration refusal on SQLite, through the entry points the server
// uses: open(schema:), openExisting(schema:), migrate(to:) and replayLadder.
// Each entry checks every table name its declaration carries before any SQL
// runs, and throws StorageError.invalidIdentifier(name:) carrying the first
// failing name in declaration order. A refused call leaves nothing behind: no
// table is created, the stored schema version is unchanged, and the file's
// table list is the same as it was before the call.
//
// The table list is read through a raw SQLite connection on the file, so the
// check sees what is on disk and not what the backend reports about itself.
//
// C2 extends the same refusal to every column name and every index name a
// declaration carries (R1-R9 under "C2", in TableNameRegistrationTests+ColumnNames.swift
// and +MigrationNames.swift), and to the names a migration
// operation carries. The R1-R6 declarations are checked on open and openExisting,
// and R7-R9 are migrations checked on migrate. The pass vector shows a
// reserved-word column and index name register, and a row round-trip through
// the public rowStore.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

@Suite("Table-name registration refusal (SQLite)", .persistenceScratchDirectory)
struct TableNameRegistrationTests {

    // MARK: R1: a table named a"b

    /// R1, open: a table named `a"b` is refused with that exact name, and the
    /// fresh file holds no table at all afterwards, so nothing named `a"b`
    /// was created.
    @Test("R1 open refuses a table named a\"b and creates no table")
    func openRefusesQuoteInTableName() async throws {
        let url = PersistenceScratchDirectory.url("r1-open.sqlite")
        let storage = try makeStorage(url)
        let schema = SchemaDeclaration(kitID: "RegR1", version: 1, tables: [table("a\"b")])
        await expectRefused(named: "a\"b") { try await storage.open(schema: schema) }
        await storage.close()
        #expect(try tableNames(at: url).isEmpty)
    }

    /// R1, openExisting: the same refusal against an existing file. The file's
    /// table list is unchanged, so openExisting wrote nothing while refusing.
    @Test("R1 openExisting refuses a table named a\"b and leaves the file as it was")
    func openExistingRefusesQuoteInTableName() async throws {
        let url = PersistenceScratchDirectory.url("r1-existing.sqlite")
        try await seedValidEstate(at: url)
        let before = try tableNames(at: url)
        let reader = try makeStorage(url)
        let schema = SchemaDeclaration(kitID: "RegSeed", version: 1, tables: [table("t_ok"), table("a\"b")])
        await expectRefused(named: "a\"b") { try await reader.openExisting(schema: schema) }
        await reader.close()
        #expect(try tableNames(at: url) == before)
    }

    // MARK: R2: a table named 9abc

    /// R2, open: a table name that starts with a digit is refused with its
    /// exact name, and no table is created.
    @Test("R2 open refuses a table named 9abc and creates no table")
    func openRefusesLeadingDigitTableName() async throws {
        let url = PersistenceScratchDirectory.url("r2-open.sqlite")
        let storage = try makeStorage(url)
        let schema = SchemaDeclaration(kitID: "RegR2", version: 1, tables: [table("9abc")])
        await expectRefused(named: "9abc") { try await storage.open(schema: schema) }
        await storage.close()
        #expect(try tableNames(at: url).isEmpty)
    }

    /// R2, openExisting: the same refusal against an existing file, which is
    /// left as it was.
    @Test("R2 openExisting refuses a table named 9abc and leaves the file as it was")
    func openExistingRefusesLeadingDigitTableName() async throws {
        let url = PersistenceScratchDirectory.url("r2-existing.sqlite")
        try await seedValidEstate(at: url)
        let before = try tableNames(at: url)
        let reader = try makeStorage(url)
        let schema = SchemaDeclaration(kitID: "RegSeed", version: 1, tables: [table("t_ok"), table("9abc")])
        await expectRefused(named: "9abc") { try await reader.openExisting(schema: schema) }
        await reader.close()
        #expect(try tableNames(at: url) == before)
    }

    // MARK: R3: an index whose table is bad-name

    /// R3, open: a valid table `t_ok` declared alongside an index on the table
    /// `bad-name` is refused with `bad-name`. The valid table is not created,
    /// because the whole declaration is checked before any table is.
    @Test("R3 open refuses an index on table bad-name and does not create t_ok")
    func openRefusesIndexOnBadTable() async throws {
        let url = PersistenceScratchDirectory.url("r3-open.sqlite")
        let storage = try makeStorage(url)
        let schema = SchemaDeclaration(
            kitID: "RegR3", version: 1, tables: [table("t_ok")],
            indices: [IndexDeclaration(name: "idx_bad", table: "bad-name", columns: ["id"])])
        await expectRefused(named: "bad-name") { try await storage.open(schema: schema) }
        await storage.close()
        #expect(try tableNames(at: url).isEmpty)
    }

    /// R3, openExisting: the same index refusal against an existing file, which
    /// is left as it was.
    @Test("R3 openExisting refuses an index on table bad-name and leaves the file as it was")
    func openExistingRefusesIndexOnBadTable() async throws {
        let url = PersistenceScratchDirectory.url("r3-existing.sqlite")
        try await seedValidEstate(at: url)
        let before = try tableNames(at: url)
        let reader = try makeStorage(url)
        let schema = SchemaDeclaration(
            kitID: "RegSeed", version: 1, tables: [table("t_ok")],
            indices: [IndexDeclaration(name: "idx_bad", table: "bad-name", columns: ["id"])])
        await expectRefused(named: "bad-name") { try await reader.openExisting(schema: schema) }
        await reader.close()
        #expect(try tableNames(at: url) == before)
    }

    // MARK: R4: migrate to v2 with a createTable named x"y

    /// R4, migrate: a v1 estate is migrated to a v2 whose migration creates a
    /// table named `x"y`. The migration is refused with that name, the stored
    /// schema version stays at 1, and the table list is unchanged.
    @Test("R4 migrate refuses a createTable named x\"y and keeps the stored version at 1")
    func migrateRefusesQuoteInCreateTable() async throws {
        let url = PersistenceScratchDirectory.url("r4.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: SchemaDeclaration(kitID: "RegR4", version: 1, tables: [table("t_ok")]))
        let before = try tableNames(at: url)
        let v2 = SchemaDeclaration(kitID: "RegR4", version: 2, tables: [table("t_ok")], migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: [.createTable(table("x\"y"))]),
        ])
        await expectRefused(named: "x\"y") { try await storage.migrate(to: v2) }
        #expect(try await storage.currentSchemaVersion() == 1)
        #expect(try tableNames(at: url) == before)
        await storage.close()
    }

    // MARK: R5: declaration order

    /// R5, open: the declaration is [`t_ok`, `a"b`, `9abc`]. Two names fail;
    /// the error names `a"b`, the first failing name in declaration order, and
    /// not `9abc`. No table is created.
    @Test("R5 open names the first failing table in declaration order")
    func openNamesFirstFailingTable() async throws {
        let url = PersistenceScratchDirectory.url("r5-open.sqlite")
        let storage = try makeStorage(url)
        let schema = SchemaDeclaration(kitID: "RegR5", version: 1, tables: [
            table("t_ok"), table("a\"b"), table("9abc"),
        ])
        await expectRefused(named: "a\"b") { try await storage.open(schema: schema) }
        await storage.close()
        #expect(try tableNames(at: url).isEmpty)
    }

    /// R5, openExisting: the same order rule against an existing file. The
    /// first failing name is `a"b`, and the file is left as it was.
    @Test("R5 openExisting names the first failing table in declaration order")
    func openExistingNamesFirstFailingTable() async throws {
        let url = PersistenceScratchDirectory.url("r5-existing.sqlite")
        try await seedValidEstate(at: url)
        let before = try tableNames(at: url)
        let reader = try makeStorage(url)
        let schema = SchemaDeclaration(kitID: "RegSeed", version: 1, tables: [
            table("t_ok"), table("a\"b"), table("9abc"),
        ])
        await expectRefused(named: "a\"b") { try await reader.openExisting(schema: schema) }
        await reader.close()
        #expect(try tableNames(at: url) == before)
    }

    // MARK: R6: replayLadder with a bad second hop

    /// R6 positive control: a ladder with valid names replays and adds column
    /// `a` to `things`. It shows that column `a` is absent in the refusal test
    /// below because of the refusal, not because replayLadder never adds columns.
    @Test("R6 control: replayLadder with valid names adds the hop column")
    func replayLadderWithValidNamesAddsHopColumn() async throws {
        let url = PersistenceScratchDirectory.url("r6-control.sqlite")
        let storage = try await openStampedAt20(url)
        #expect(try columnNames(of: "things", at: url).contains("a") == false,
                "the column must not exist before the replay")
        let valid = SchemaDeclaration(kitID: "RegR6", version: 20, tables: [table("things")], migrations: [
            Migration(fromVersion: 10, toVersion: 20, operations: [
                .addColumn(table: "things", column: .text("a", nullable: true)),
            ]),
        ])
        try await storage.replayLadder(schema: valid, fromVersion: 10)
        #expect(try columnNames(of: "things", at: url).contains("a"), "the replay must add column a")
        await storage.close()
    }

    /// R6, replayLadder: a two-hop ladder whose second hop adds a column to the
    /// table `a"b` is refused with that name. Hop one is valid and would add
    /// column `a` to `things` if the replay ran it, so the assertion that `a`
    /// is absent afterwards shows the refusal came before every hop's SQL and
    /// not partway through the ladder. A backend that checked names per hop
    /// would run hop one, add `a`, and fail this test.
    @Test("R6 replayLadder refuses a bad second hop before the first hop's SQL runs")
    func replayLadderRefusesBadHopTable() async throws {
        let url = PersistenceScratchDirectory.url("r6.sqlite")
        let storage = try await openStampedAt20(url)
        let before = try tableNames(at: url)
        let ladder = SchemaDeclaration(kitID: "RegR6", version: 20, tables: [table("things")], migrations: [
            Migration(fromVersion: 10, toVersion: 19, operations: [
                .addColumn(table: "things", column: .text("a", nullable: true)),
            ]),
            Migration(fromVersion: 19, toVersion: 20, operations: [
                .addColumn(table: "a\"b", column: .text("x", nullable: true)),
            ]),
        ])
        await expectRefused(named: "a\"b") { try await storage.replayLadder(schema: ladder, fromVersion: 10) }
        #expect(try columnNames(of: "things", at: url).contains("a") == false,
                "the valid first hop must not run: the refusal comes before any SQL")
        #expect(try columnNames(of: "a\"b", at: url).isEmpty, "no table named a\"b may be left behind")
        #expect(try tableNames(at: url) == before)
        await storage.close()
    }
}
