// OpenExistingPostgreSQLTests.swift
//
// Read-only registration (`openExisting(schema:)`) on PostgreSQL.
//
// Live: each case runs on a database of its own (`.freshPostgreSQLDatabase`).
// Without POSTGRES_TEST_URL the trait reports each case skipped, or failed when
// POSTGRES_TEST_REQUIRED is exactly 1.
//
// The legacy layout: a raw `legacy(id TEXT, body TEXT)` table is created by a
// `.custom` hop, one row is inserted by a second hop, and kit `legacy` is stamped at
// the version under test. A second store over the same database then calls
// `openExisting` with a declaration of that layout. The table list is read on an
// admin connection, so the check does not run through the code under test.
//
// PostgreSQL keeps no per-table owner, and a same-named table takes the newer
// declaration, so the SQLite cross-kit refusal has no case here.

import Foundation
import PersistenceKit
import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Testing

/// `legacy(id text, body text)`: the layout the second store registers.
private let legacyTable = TableDeclaration(
    name: "legacy", columns: [.text("id"), .text("body")], primaryKey: ["id"])

private let createLegacy = "CREATE TABLE legacy (id TEXT PRIMARY KEY, body TEXT)"
private let seedLegacy = "INSERT INTO legacy (id, body) VALUES ('row-1', 'hello legacy')"

/// The raw setup under kit `legacy` at `version` (2 or 3). The hops are raw SQL, so
/// the setup store declares no table. Hops past `version` are left out.
private func legacySetup(version: Int) -> SchemaDeclaration {
    let hops = [
        Migration(fromVersion: 0, toVersion: 1, operations: [
            .custom(sqlite: createLegacy, postgresql: createLegacy),
        ]),
        Migration(fromVersion: 1, toVersion: 2, operations: [
            .custom(sqlite: seedLegacy, postgresql: seedLegacy),
        ]),
        Migration(fromVersion: 2, toVersion: 3, operations: []),
    ]
    return SchemaDeclaration(
        kitID: "legacy", version: version, tables: [],
        migrations: hops.filter { $0.toVersion <= version })
}

/// The declaration a second store registers for kit `legacy` at `version`.
private func legacySchema(version: Int, tables: [TableDeclaration] = [legacyTable]) -> SchemaDeclaration {
    SchemaDeclaration(kitID: "legacy", version: version, tables: tables)
}

/// A PostgreSQL store on the database at `url`, with a two-connection pool.
private func makePostgreSQLStorage(_ url: String) -> PostgreSQLStorage {
    PostgreSQLStorage(configuration: EstateConfiguration(
        estateID: UUID(),
        backend: .postgresql(connectionString: url, poolSize: 2)))
}

/// The StorageError that `body` throws. nil when `body` returns, or when it
/// throws some other error, which is recorded as an issue.
private func thrownStorageError(_ body: () async throws -> Void) async -> StorageError? {
    do {
        try await body()
        return nil
    } catch let error as StorageError {
        return error
    } catch {
        Issue.record("expected a StorageError, got \(error)")
        return nil
    }
}

/// The name of every base table and partitioned table, in every schema except the
/// system ones, read on an admin connection. Reads the catalog, not the estate's
/// pool, so the check does not depend on the code under test.
private func tableList(_ url: String) async throws -> [String] {
    let sql = "SELECT c.relname::text FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace "
        + "WHERE c.relkind IN ('r', 'p') AND n.nspname NOT IN ('pg_catalog', 'information_schema') ORDER BY 1"
    return try await PostgreSQLTestDatabase.strings(sql, in: url)
}

struct OpenExistingPostgreSQLTests {

    /// Every native type emitted by open is accepted by a second storage's
    /// read-only registration, including PostgreSQL's expanded timestamp spelling.
    @Test(.freshPostgreSQLDatabase) func openExistingAcceptsEveryColumnTypeCreatedByOpen() async throws {
        let url = try #require(PostgreSQLTestDatabase.url, "the case lacks .freshPostgreSQLDatabase")
        let types: [ColumnType] = [
            .uuid, .bitmap, .text, .timestamp, .float, .int, .bool, .blob, .json, .hlc, .fingerprint,
        ]
        let schema = SchemaDeclaration(kitID: "all_types", version: 1, tables: [
            TableDeclaration(name: "all_types", columns: types.map {
                ColumnDeclaration(name: "value_\($0.rawValue)", type: $0)
            }, primaryKey: ["value_uuid"]),
        ])
        let setup = makePostgreSQLStorage(url)
        try await setup.open(schema: schema)
        await setup.close()

        let storage = makePostgreSQLStorage(url)
        let before = try await tableList(url)
        try await storage.openExisting(schema: schema)
        #expect(try await tableList(url) == before)
        await storage.close()
    }

    /// The second store's openExisting succeeds without DDL: the table list is
    /// identical before and after, and a whole-row and a projected read both decode
    /// `body` as text.
    @Test(.freshPostgreSQLDatabase) func openExistingRegistersWithoutDDL() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let setup = makePostgreSQLStorage(url)
        try await setup.open(schema: legacySetup(version: 3))
        await setup.close()

        let storage = makePostgreSQLStorage(url)
        let before = try await tableList(url)
        try await storage.openExisting(schema: legacySchema(version: 3))
        let after = try await tableList(url)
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
    @Test(.freshPostgreSQLDatabase) func ledgerBehindDeclaredVersionIsRefused() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let setup = makePostgreSQLStorage(url)
        try await setup.open(schema: legacySetup(version: 2))
        await setup.close()

        let storage = makePostgreSQLStorage(url)
        let before = try await tableList(url)
        let error = await thrownStorageError { try await storage.openExisting(schema: legacySchema(version: 3)) }
        #expect(error == StorageError.constraintViolation(detail: "frozen schema requires migration: legacy"))
        let after = try await tableList(url)
        #expect(after == before, "a refused openExisting must touch nothing")
        await storage.close()
    }

    /// `missing` is declared but not in the catalog.
    @Test(.freshPostgreSQLDatabase) func declaredTableMissingIsIncomplete() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let setup = makePostgreSQLStorage(url)
        try await setup.open(schema: legacySetup(version: 3))
        await setup.close()

        let storage = makePostgreSQLStorage(url)
        let missing = TableDeclaration(name: "missing", columns: [.text("id")], primaryKey: ["id"])
        let error = await thrownStorageError {
            try await storage.openExisting(schema: legacySchema(version: 3, tables: [missing]))
        }
        #expect(error == StorageError.constraintViolation(detail: "frozen schema is incomplete: missing"))
        await storage.close()
    }

    /// `body` is TEXT in the catalog, and the declaration says integer. The PostgreSQL
    /// check compares against the type its own DDL emits for the ColumnType.
    @Test(.freshPostgreSQLDatabase) func declaredColumnTypeDiffersIsIncomplete() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let setup = makePostgreSQLStorage(url)
        try await setup.open(schema: legacySetup(version: 3))
        await setup.close()

        let storage = makePostgreSQLStorage(url)
        let wrongType = TableDeclaration(name: "legacy", columns: [.text("id"), .int("body")], primaryKey: ["id"])
        let error = await thrownStorageError {
            try await storage.openExisting(schema: legacySchema(version: 3, tables: [wrongType]))
        }
        #expect(error == StorageError.constraintViolation(detail: "frozen schema is incomplete: legacy"))
        await storage.close()
    }

    /// The registered table is found, and a later hop of kit `legacy` at version 4
    /// drops it, after which it is not found.
    @Test(.freshPostgreSQLDatabase) func legacyTableIsPresentThenDroppedByALaterHop() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let setup = makePostgreSQLStorage(url)
        try await setup.open(schema: legacySetup(version: 3))
        await setup.close()

        let storage = makePostgreSQLStorage(url)
        try await storage.openExisting(schema: legacySchema(version: 3))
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
