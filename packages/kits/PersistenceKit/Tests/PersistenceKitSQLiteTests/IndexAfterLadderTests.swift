// IndexAfterLadderTests.swift
//
// A schema's declared indices are created only after the migration ladder has
// run, on every successful open: a fresh estate, an upgrade across a hop, and a
// reopen at the current version. Creating them first breaks an index whose
// predicate names a column that a ladder hop adds. PostgreSQL then fails the
// open with "column does not exist" (the PostgreSQL side is in
// PostgreSQLIndexAfterLadderTests.swift).
//
// SQLite likewise refuses the unresolved column with DQS disabled, so an index
// naming "operational_bitmap" cannot be created before the hop adds that column.
// The ordering is proved directly: the 1->2 hop carries a custom SQL probe that
// counts the table's indices while the hop runs.
//
// Fixture: a local reproduction of CorpusKit's CorpusIndexStateStore. The kit
// id and table name are the reproduction's own, because PersistenceKit's tests
// do not import CorpusKit.

import Foundation
import PersistenceKit
@testable import PersistenceKitSQLite
import SQLite3
import Testing
import PersistenceKitTestSupport

@Suite("SQLite: indices are created after the migration ladder", .persistenceScratchDirectory)
struct IndexAfterLadderTests {

    private static let kitID = "pk_index_after_ladder_swift"
    private static let table = "pk_ial_state_swift"
    private static let indexName = "idx_pk_ial_swift_shared_rows_retained"
    private static let probeTable = "pk_ial_probe_swift"

    /// v1: the table as it shipped, before the bitmap column existed.
    private static let v1 = SchemaDeclaration(kitID: kitID, version: 1, tables: [
        TableDeclaration(name: table, columns: [.text("content_id"), .text("payload")],
                         primaryKey: ["content_id"]),
    ])

    /// The index's partial predicate. Its column is the one the 1->2 hop adds,
    /// so the index can be created only once that hop has run.
    private static let indexDeclaration = IndexDeclaration(
        name: indexName, table: table, columns: ["content_id"],
        predicate: .bitmaskAll(Column(table: table, name: "operational_bitmap"), mask: 65537))

    /// The 1->2 hop's own SQL. It records how many indices on `table` carry the
    /// index's name at the moment the hop runs: 0 if the index is created after
    /// the ladder, 1 if it was created before. The probe table is written as
    /// `CREATE TABLE AS` so the result survives the hop's commit and can be read
    /// back over a read-only connection after the storage closes.
    private static let probeSQL = """
        CREATE TABLE "\(probeTable)" AS SELECT count(*) AS n FROM sqlite_master \
        WHERE type='index' AND name='\(indexName)'
        """

    /// v2: the bitmap column arrives through the 1->2 hop. `indices` is the
    /// declared index list; `probing` adds the probe to the hop.
    private static func v2(indices: [IndexDeclaration] = [], probing: Bool = false) -> SchemaDeclaration {
        var operations: [SchemaOperation] = [
            .addColumn(table: table, column: .bitmap("operational_bitmap")),
        ]
        if probing {
            // The probe is SQLite-only; PostgreSQL skips it (postgresql: nil).
            operations.append(.custom(sqlite: probeSQL, postgresql: nil))
        }
        return SchemaDeclaration(kitID: kitID, version: 2, tables: [
            TableDeclaration(name: table,
                             columns: [.text("content_id"), .text("payload"), .bitmap("operational_bitmap")],
                             primaryKey: ["content_id"]),
        ], indices: indices, migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: operations),
        ])
    }

    /// A new file-backed storage on `url`. The file is created by the first open.
    private static func storage(_ url: URL) throws -> SQLiteStorage {
        try SQLiteStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .sqlite(url: url, busyTimeout: 5.0)))
    }

    /// A fresh estate file in the running test case's scratch directory.
    private static func estateFile() throws -> URL {
        try PersistenceScratchDirectory.directory("index-after-ladder").appendingPathComponent("estate.sqlite")
    }

    /// The first column of every row `sql` returns, read over a read-only
    /// connection to `url` so the assertions do not touch the storage under test.
    /// A failed prepare comes back as one string naming the SQLite error, so a
    /// failing assertion says why.
    private static func strings(_ sql: String, in url: URL) throws -> [String] {
        var db: OpaquePointer?
        guard try SQLiteOpen.sqliteOpenV2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            return ["<open failed>"]
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return ["<prepare failed: \(String(cString: sqlite3_errmsg(db)))>"]
        }
        defer { sqlite3_finalize(stmt) }
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(String(cString: sqlite3_column_text(stmt, 0)))
        }
        return out
    }

    /// The `sql` of every index in sqlite_master with the fixture index's name.
    private static func indexSQL(in url: URL) throws -> [String] {
        try strings("SELECT sql FROM sqlite_master WHERE type = 'index' AND name = '\(indexName)'", in: url)
    }

    /// The names of the fixture table's columns that match `column`.
    private static func columnNamed(_ column: String, in url: URL) throws -> [String] {
        try strings("SELECT name FROM pragma_table_info('\(table)') WHERE name = '\(column)'", in: url)
    }

    // MARK: - Ordering

    @Test("the 1->2 hop runs before the declared index exists, and the index exists after open")
    func indexIsNotCreatedUntilTheLadderHasRun() async throws {
        let url = try Self.estateFile()
        let first = try Self.storage(url)
        do {
            try await first.open(schema: Self.v1)
            _ = try await first.rowStore.insert(
                table: Self.table, values: ["content_id": .text("c1"), "payload": .text("p")])
        } catch {
            await first.close()
            throw error
        }
        await first.close()

        // Keep the open's error rather than throwing, so the probe and the
        // catalog checks below still report what the estate looks like.
        let upgraded = try Self.storage(url)
        var openFailure: (any Error)?
        do {
            try await upgraded.open(schema: Self.v2(indices: [Self.indexDeclaration], probing: true))
        } catch {
            openFailure = error
        }
        await upgraded.close()

        #expect(openFailure == nil,
                "opening v2 over a v1 estate must succeed: \(openFailure.map { "\($0)" } ?? "none")")
        #expect(try Self.strings("SELECT \"n\" FROM \"\(Self.probeTable)\"", in: url) == ["0"],
                "the 1->2 hop must see no index named \(Self.indexName): the index is created after the ladder")
        let ddl = try Self.indexSQL(in: url)
        #expect(ddl.count == 1, "the declared index exists after open: \(ddl)")
        #expect(ddl.first?.contains("operational_bitmap") == true, "the index DDL names the new column: \(ddl)")
        #expect(try Self.columnNamed("operational_bitmap", in: url) == ["operational_bitmap"],
                "the 1->2 hop added operational_bitmap")
    }

    // MARK: - Reopen at the current version

    @Test("reopening at the current version creates an index the first open did not declare")
    func reopenAtCurrentVersionCreatesTheDeclaredIndex() async throws {
        let url = try Self.estateFile()
        let first = try Self.storage(url)
        do {
            // The first open declares no index, so none can exist yet.
            try await first.open(schema: Self.v2())
        } catch {
            await first.close()
            throw error
        }
        await first.close()
        #expect(try Self.indexSQL(in: url).isEmpty, "the first open declared no index")

        // The estate is already at version 2, so this open takes the path that
        // runs no hop. The index must still be created on it.
        let second = try Self.storage(url)
        var reopenFailure: (any Error)?
        do {
            try await second.open(schema: Self.v2(indices: [Self.indexDeclaration]))
        } catch {
            reopenFailure = error
        }
        await second.close()

        #expect(reopenFailure == nil,
                "reopening v2 must succeed: \(reopenFailure.map { "\($0)" } ?? "none")")
        let ddl = try Self.indexSQL(in: url)
        #expect(ddl.count == 1, "the reopen creates the declared index: \(ddl)")
        #expect(ddl.first?.contains("operational_bitmap") == true, "the index DDL names the new column: \(ddl)")
    }

    // MARK: - Fresh estate

    @Test("a fresh estate opened at version 2 has the column and the declared index")
    func freshEstateAtVersionTwoHasColumnAndIndex() async throws {
        let url = try Self.estateFile()
        let storage = try Self.storage(url)
        do {
            try await storage.open(schema: Self.v2(indices: [Self.indexDeclaration]))
        } catch {
            await storage.close()
            throw error
        }
        await storage.close()

        #expect(try Self.columnNamed("operational_bitmap", in: url) == ["operational_bitmap"])
        let ddl = try Self.indexSQL(in: url)
        #expect(ddl.count == 1, "the fresh estate carries the declared index: \(ddl)")
        #expect(ddl.first?.contains("operational_bitmap") == true, "the index DDL names the new column: \(ddl)")
    }
}
