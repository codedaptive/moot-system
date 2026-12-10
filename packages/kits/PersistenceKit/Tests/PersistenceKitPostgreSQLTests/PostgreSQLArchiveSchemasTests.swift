// PostgreSQLArchiveSchemasTests.swift
//
// The PostgreSQL archive of estate-ID schemas
// (`PostgreSQLStorage.archiveEstateIDSchemas()`).
//
// Before one estate per database, each estate had its own `pk_<estate id>`
// schema. Those debris schemas are not read by the estate schema any more.
// The archive moves every relation of each such schema into `moot_archive`
// under a collision-free name, records the mapping in
// `_moot_archive_manifest`, and drops nothing.
//
// - Only names of the form `pk_` + 32 hex digits, or `pk_` + the 8-4-4-4-12
//   hyphenated form, are estate-ID schemas. Every other name is left alone.
// - The two old forms are the lower-case simple form (Rust's
//   `format!("pk_{}", estate_id.simple())`) and the upper-case hyphenated
//   form (Swift's `"pk_" + estateID.uuidString`).
// - Archived names are `a_` + md5 of `schema.name`, computed by the server,
//   so both ports agree byte for byte. A name taken in `moot_archive` or in
//   the source schema, by a relation or by a type, gets `_2`, then `_3`, and
//   so on.
//
// The live cases run on POSTGRES_TEST_URL, each on a database of its own
// (`.freshPostgreSQLDatabase`); when the variable is absent each is a recorded
// skip, or a failure when POSTGRES_TEST_REQUIRED is exactly 1. The predicate cases need no server. The cases
// mirror rust/tests/postgres_archive_schemas/ one for one, with the same
// vectors and assertions, plus the taken-type-name case that exists in both
// ports. The expected archived names are asked of the server (`md5` in SQL),
// not reimplemented here.
//
// Two differences from the Rust file. The Swift pool creates the estate
// schema `moot` the first time a connection opens, so no case here asserts
// that `moot` is absent; a case that needs `moot` to hold a table creates it
// before the storage is built. And the driver's query takes one statement, so
// the Rust file's multi-statement scripts are sent one statement at a time, in
// order, each committing on its own. As the Rust file keeps one client per
// case, each live case sends its fixture statements and catalog reads through
// one admin connection (`PostgreSQLTestDatabase.withStatements`); the archive
// itself runs on a storage of its own.

@testable import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Foundation
import PersistenceKit
import Testing

@Suite("PostgreSQL archive of estate-ID schemas")
struct PostgreSQLArchiveSchemasTests {

    // MARK: - The predicate, no server needed

    /// Both old estate-ID forms are estate-ID schema names, in either hex case.
    @Test func isEstateIDSchemaNameAcceptsBothOldFormsInAnyHexCase() {
        for name in Self.accepted + [Self.oldFormSimple, Self.oldFormHyphenated] {
            #expect(isEstateIDSchemaName(name), "\(name) is an estate-ID schema name")
        }
    }

    /// Every other name is not an estate-ID schema name.
    @Test func isEstateIDSchemaNameRejectsEveryOtherName() {
        for name in Self.rejected {
            #expect(!isEstateIDSchemaName(name), "\(name) is not an estate-ID schema name")
        }
    }

    // MARK: - The archive

    /// The predicate accepts both old estate-ID forms: each accepted schema is
    /// archived, and no other schema is moved.
    @Test(.freshPostgreSQLDatabase) func predicateAcceptsBothOldEstateIDForms() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await PostgreSQLTestDatabase.withStatements(in: url) { read in
            for schema in Self.accepted {
                try await createItems(read, schema: schema, labels: ["a"])
            }

            let got = try await archive(url)

            #expect(Set(got.map(\.sourceSchema)) == Set(Self.accepted), "exactly the accepted names are estate-ID schemas")
            for schema in Self.accepted {
                #expect(try await relationsIn(read, schema).isEmpty, "\(schema) is emptied")
                #expect(try await schemaExists(read, schema), "\(schema) still exists")
            }
        }
    }

    /// Every other name is left alone: no relation moves, the rejected schemas
    /// keep their table and row, and with nothing to move no archive is created.
    @Test(.freshPostgreSQLDatabase) func predicateLeavesEveryOtherSchemaNameAlone() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await PostgreSQLTestDatabase.withStatements(in: url) { read in
            // A typo in a vector would quietly test a different name. The lengths
            // pin the 31- and 33-digit vectors to the counts their comments state.
            #expect(Self.rejected[1].utf8.count - "pk_".utf8.count == 31, "the 31-digit vector")
            #expect(Self.rejected[2].utf8.count - "pk_".utf8.count == 33, "the 33-digit vector")
            for schema in Self.rejected {
                try await createItems(read, schema: schema, labels: ["kept"])
            }

            let got = try await archive(url)

            #expect(got.isEmpty, "no rejected name is moved: \(got)")
            for schema in Self.rejected {
                #expect(try await read("SELECT \"label\" FROM \(ident(schema)).\"items\"") == ["kept"],
                        "\(schema) keeps its table and row")
            }
            #expect(try await relationExists(read, Self.archiveSchema, Self.manifestTable) == false,
                    "no manifest is created when nothing matches")
        }
    }

    /// A database with no estate-ID schema: the call returns nothing and creates
    /// neither `moot_archive` nor the manifest. `moot` is not asserted absent:
    /// the pool creates it on connect. It holds a table here, made before the
    /// storage exists.
    @Test(.freshPostgreSQLDatabase) func noEstateIDSchemaReturnsNothingAndCreatesNoArchive() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await PostgreSQLTestDatabase.withStatements(in: url) { read in
            try await run(read,
                "CREATE SCHEMA \"moot\"",
                "CREATE TABLE \"moot\".\"estate_rows\" (\"label\" TEXT PRIMARY KEY)",
                "INSERT INTO \"moot\".\"estate_rows\" VALUES ('estate')")

            let got = try await archive(url)

            #expect(got.isEmpty, "nothing to archive: \(got)")
            #expect(try await schemaExists(read, Self.archiveSchema) == false, "moot_archive is not created")
            #expect(try await read("SELECT \"label\" FROM \"moot\".\"estate_rows\"") == ["estate"])
        }
    }
}
