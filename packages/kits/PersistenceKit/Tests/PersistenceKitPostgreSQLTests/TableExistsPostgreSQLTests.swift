// TableExistsPostgreSQLTests.swift
//
// `Storage.tableExists(_:)` on PostgreSQL.
//
// Live: each case runs on a database of its own (`.freshPostgreSQLDatabase`).
// Without POSTGRES_TEST_URL each is a recorded skip, or a failure when
// POSTGRES_TEST_REQUIRED is exactly 1, as the other PostgreSQL cases are.
//
// The rules these cases hold the implementation to:
//   - the name is bound as a parameter and resolved with to_regclass(quote_ident(...)),
//     so it resolves through the pool's pinned search_path, as reads do;
//   - a name is found only when its pg_class row has relkind 'r' or 'p'. A view
//     ('v') or an index ('i') of the same name is not a table;
//   - the match is case-sensitive, because quote_ident quotes the name;
//   - the `_storagekit_` refusal is exact, not case-folded.

import Foundation
import PersistenceKit
import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Testing

/// `t(id text pk, n integer)`: the declaration most cases open with.
private let tableT = TableDeclaration(name: "t", columns: [.text("id"), .int("n")], primaryKey: ["id"])

/// A schema for kit `tx`. `tables` defaults to `t`; the rest default to none.
private func txSchema(
    version: Int = 1,
    tables: [TableDeclaration] = [tableT],
    indices: [IndexDeclaration] = [],
    migrations: [Migration] = []
) -> SchemaDeclaration {
    SchemaDeclaration(kitID: "tx", version: version, tables: tables, indices: indices, migrations: migrations)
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

struct TableExistsPostgreSQLTests {

    /// A table the schema declares is found.
    @Test(.freshPostgreSQLDatabase) func presentDeclaredTableIsTrue() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let storage = makePostgreSQLStorage(url)
        try await storage.open(schema: txSchema())
        let present = try await storage.tableExists("t")
        #expect(present)
        await storage.close()
    }

    /// A name nothing creates is not found on a freshly opened store.
    @Test(.freshPostgreSQLDatabase) func absentNameIsFalse() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let storage = makePostgreSQLStorage(url)
        try await storage.open(schema: txSchema())
        let absent = try await storage.tableExists("nope")
        #expect(!absent)
        await storage.close()
    }

    /// A later hop of kit `tx` drops `t` and declares nothing.
    @Test(.freshPostgreSQLDatabase) func droppedByAMigrationIsFalse() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let storage = makePostgreSQLStorage(url)
        try await storage.open(schema: txSchema())
        try await storage.migrate(to: txSchema(version: 2, tables: [], migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: [.dropTable(name: "t")]),
        ]))
        let dropped = try await storage.tableExists("t")
        #expect(!dropped)
        await storage.close()
    }

    /// A `.custom` hop creates `raw_t`, which no declaration names. The catalog
    /// holds it, so it is found.
    @Test(.freshPostgreSQLDatabase) func presentButUndeclaredTableIsTrue() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let storage = makePostgreSQLStorage(url)
        try await storage.open(schema: txSchema(migrations: [
            Migration(fromVersion: 0, toVersion: 1, operations: [
                .custom(sqlite: nil, postgresql: "CREATE TABLE raw_t (id TEXT PRIMARY KEY)"),
            ]),
        ]))
        let undeclared = try await storage.tableExists("raw_t")
        #expect(undeclared)
        await storage.close()
    }

    /// Kit `tx` declares `t`, and kit `other` drops it in its own hop. Existence
    /// follows the catalog, not the declaration.
    @Test(.freshPostgreSQLDatabase) func declaredButDroppedByAnotherKitIsFalse() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let storage = makePostgreSQLStorage(url)
        try await storage.open(schema: txSchema())
        try await storage.migrate(to: SchemaDeclaration(kitID: "other", version: 1, tables: [], migrations: [
            Migration(fromVersion: 0, toVersion: 1, operations: [.dropTable(name: "t")]),
        ]))
        let absent = try await storage.tableExists("t")
        #expect(!absent)
        await storage.close()
    }

    /// A view of the name is catalogued with relkind 'v' and is not a base table, so
    /// the answer is false.
    @Test(.freshPostgreSQLDatabase) func viewIsFalse() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let storage = makePostgreSQLStorage(url)
        try await storage.open(schema: txSchema(migrations: [
            Migration(fromVersion: 0, toVersion: 1, operations: [
                .custom(sqlite: nil, postgresql: "CREATE VIEW v AS SELECT 1 AS x"),
            ]),
        ]))
        let kinds = try await PostgreSQLTestDatabase.strings(
            "SELECT relkind::text FROM pg_class WHERE relname = 'v'", in: url)
        #expect(kinds == ["v"], "the view must exist for the check to mean anything; relkind \(kinds)")
        let view = try await storage.tableExists("v")
        #expect(!view)
        await storage.close()
    }

    /// An index named `ix_t_n` is catalogued with relkind 'i' and is not a table, so
    /// the answer is false.
    @Test(.freshPostgreSQLDatabase) func indexNameIsFalse() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let storage = makePostgreSQLStorage(url)
        try await storage.open(schema: txSchema(indices: [
            IndexDeclaration(name: "ix_t_n", table: "t", columns: ["n"]),
        ]))
        let kinds = try await PostgreSQLTestDatabase.strings(
            "SELECT relkind::text FROM pg_class WHERE relname = 'ix_t_n'", in: url)
        #expect(kinds == ["i"], "the index must exist for the check to mean anything; relkind \(kinds)")
        let index = try await storage.tableExists("ix_t_n")
        #expect(!index)
        await storage.close()
    }

    /// quote_ident quotes the name, so `T` does not find `t`.
    @Test(.freshPostgreSQLDatabase) func nameIsCaseSensitiveOnPostgreSQL() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let storage = makePostgreSQLStorage(url)
        try await storage.open(schema: txSchema())
        let otherCase = try await storage.tableExists("T")
        #expect(!otherCase)
        await storage.close()
    }

    /// Each name fails validation before any SQL runs, and the error carries the name
    /// unchanged.
    @Test(.freshPostgreSQLDatabase) func invalidIdentifiersThrowInvalidIdentifier() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let storage = makePostgreSQLStorage(url)
        try await storage.open(schema: txSchema())
        for name in ["a.b", "", "x;--"] {
            let error = await thrownStorageError { _ = try await storage.tableExists(name) }
            #expect(error == StorageError.invalidIdentifier(name: name), "name \(name)")
        }
        await storage.close()
    }

    /// The exact `_storagekit_` prefix is refused. The other ASCII case is not
    /// reserved on PostgreSQL, so it is looked up and not found.
    @Test(.freshPostgreSQLDatabase) func reservedPrefixIsExactOnPostgreSQL() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let storage = makePostgreSQLStorage(url)
        try await storage.open(schema: txSchema())
        let error = await thrownStorageError { _ = try await storage.tableExists("_storagekit_meta") }
        #expect(error == StorageError.invalidQuery(detail: "reserved table name: _storagekit_meta"))
        let otherCase = try await storage.tableExists("_STORAGEKIT_meta")
        #expect(!otherCase)
        await storage.close()
    }

    /// After `close()` the pool refuses checkouts. The failure is backendUnavailable,
    /// never a false answer.
    @Test(.freshPostgreSQLDatabase) func closedPoolThrowsBackendUnavailableNotFalse() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        let storage = makePostgreSQLStorage(url)
        try await storage.open(schema: txSchema())
        await storage.close()
        let error = await thrownStorageError { _ = try await storage.tableExists("t") }
        switch error {
        case .backendUnavailable?:
            break
        default:
            Issue.record("tableExists after close: expected backendUnavailable, got \(String(describing: error))")
        }
    }
}
