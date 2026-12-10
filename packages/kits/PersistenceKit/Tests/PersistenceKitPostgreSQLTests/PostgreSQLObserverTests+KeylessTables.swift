// PostgreSQLObserverTests+KeylessTables.swift
//
// PostgreSQLObserverTests: tables with no key column, and an undeclared table keyed by row_id
// (PostgreSQLObserverTests.swift holds the suite and its traits).

@testable import PersistenceKitPostgreSQL
import Foundation
import PersistenceKit
import PersistenceKitPostgreSQLTestSupport
import Testing

extension PostgreSQLObserverTests {
    /// G11 (K-479, SPEC B-11). An UPDATE or DELETE on a table with no key column
    /// must succeed, return its affected-row count, and record no change. Counting
    /// `RETURNING 1` rows must not require a row_id column. Two tables cover both ways a
    /// table can lack a key: `no_key_declared` is in the opened schema with an empty
    /// primary key and no row_id column; `no_key_undeclared` was created by a custom
    /// migration and sits outside the opened schema.
    @Test(.enabled(if: PostgreSQLTestDatabase.liveTestsNotSkipped, PostgreSQLTestDatabase.skippedMessage),
          .freshPostgreSQLDatabase)
    func postgresUpdateAndDeleteWithoutAKeyColumnSucceed() async throws {
        try await withLiveStorage { storage in
            // Re-open with the keyless table declared, as G10 does. The primary key is empty.
            let declared = TableDeclaration(
                name: "no_key_declared",
                columns: [.text("name"), .text("v")],
                primaryKey: [])
            try await storage.open(schema: SchemaDeclaration(
                kitID: Self.schema.kitID, version: Self.schema.version, tables: [declared]))
            for (name, value) in [("a", "1"), ("b", "2")] {
                _ = try await storage.rowStore.insert(
                    table: "no_key_declared", values: ["name": .text(name), "v": .text(value)])
            }
            await pgNoKeyColumnRoundTrip("no_key_declared", storage: storage)

            // Version 2 lists only `no_key_declared`, so the table the migration creates
            // and seeds is undeclared. Its rows match the declared table's: (a, 1) and (b, 2).
            let create = #"CREATE TABLE "no_key_undeclared" ("name" TEXT NOT NULL, "v" TEXT NOT NULL)"#
            let seed = #"INSERT INTO "no_key_undeclared" ("name", "v") VALUES ('a', '1'), ('b', '2')"#
            try await storage.migrate(to: SchemaDeclaration(
                kitID: Self.schema.kitID, version: 2, tables: [declared],
                migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                    .custom(sqlite: create, postgresql: create),
                    .custom(sqlite: seed, postgresql: seed),
                ])]))
            await pgNoKeyColumnRoundTrip("no_key_undeclared", storage: storage)
        }
    }

    /// The transaction-block twin of G11 (SPEC B-11). The same two no-key tables, with the
    /// UPDATE and DELETE run inside one transaction block. The observer must deliver nothing
    /// once the block commits.
    @Test(.enabled(if: PostgreSQLTestDatabase.liveTestsNotSkipped, PostgreSQLTestDatabase.skippedMessage),
          .freshPostgreSQLDatabase)
    func postgresUpdateAndDeleteWithoutAKeyColumnSucceedInATransaction() async throws {
        try await withLiveStorage { storage in
            let declared = TableDeclaration(
                name: "no_key_declared",
                columns: [.text("name"), .text("v")],
                primaryKey: [])
            try await storage.open(schema: SchemaDeclaration(
                kitID: Self.schema.kitID, version: Self.schema.version, tables: [declared]))
            for (name, value) in [("a", "1"), ("b", "2")] {
                _ = try await storage.rowStore.insert(
                    table: "no_key_declared", values: ["name": .text(name), "v": .text(value)])
            }
            await pgNoKeyColumnTransactionRoundTrip("no_key_declared", storage: storage)

            let create = #"CREATE TABLE "no_key_undeclared" ("name" TEXT NOT NULL, "v" TEXT NOT NULL)"#
            let seed = #"INSERT INTO "no_key_undeclared" ("name", "v") VALUES ('a', '1'), ('b', '2')"#
            try await storage.migrate(to: SchemaDeclaration(
                kitID: Self.schema.kitID, version: 2, tables: [declared],
                migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [
                    .custom(sqlite: create, postgresql: create),
                    .custom(sqlite: seed, postgresql: seed),
                ])]))
            await pgNoKeyColumnTransactionRoundTrip("no_key_undeclared", storage: storage)
        }
    }

    /// An undeclared dataset table with a row_id key, on a live database (SPEC B-11). The
    /// table sits outside the opened schema, has a `row_id` TEXT column and no primary key,
    /// so each UPDATE and DELETE change is keyed by its row_id, read as UUID text. The pooled
    /// half checks that each change arrives with its statement; the transaction half checks
    /// that its changes arrive at commit.
    @Test(.enabled(if: PostgreSQLTestDatabase.liveTestsNotSkipped, PostgreSQLTestDatabase.skippedMessage),
          .freshPostgreSQLDatabase)
    func postgresUndeclaredTableWithRowIdKeysUpdateAndDelete() async throws {
        try await withLiveStorage { storage in
            let r1 = try #require(UUID(uuidString: "11111111-1111-4111-8111-111111111111"))
            let r2 = try #require(UUID(uuidString: "22222222-2222-4222-8222-222222222222"))
            let r3 = try #require(UUID(uuidString: "33333333-3333-4333-8333-333333333333"))
            try await pgUndeclaredRowIDPooled(storage, r1: r1, r2: r2, r3: r3)
            try await pgUndeclaredRowIDTransaction(storage, r1: r1, r2: r2, r3: r3)
        }
    }
}
