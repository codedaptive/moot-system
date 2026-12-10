// PostgreSQLArchiveSchemasTests+TakenNames.swift
//
// PostgreSQLArchiveSchemasTests: a taken archived, type or array type name is suffixed
// (PostgreSQLArchiveSchemasTests.swift holds the suite and its traits).

@testable import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Foundation
import PersistenceKit
import Testing

extension PostgreSQLArchiveSchemasTests {
    /// A name already taken in `moot_archive` is not overwritten: the relation
    /// that would take it gets `_2`, and the table that holds the name keeps its
    /// row and its columns.
    @Test(.freshPostgreSQLDatabase) func aTakenArchivedNameIsSuffixedAndTheExistingTableIsUntouched() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await PostgreSQLTestDatabase.withStatements(in: url) { read in
            let schema = Self.oldFormSimple
            try await createItems(read, schema: schema, labels: ["alpha"])
            // The first relation in sorted order is the meta table; its name is the
            // one a table already holds in the archive.
            let meta = "_storagekit_meta"
            try await run(read,
                "CREATE TABLE \(ident(schema)).\(ident(meta)) (\"key\" TEXT PRIMARY KEY, \"value\" TEXT NOT NULL)",
                "INSERT INTO \(ident(schema)).\(ident(meta)) VALUES ('schema_version:persistence-kit', '1')")
            let taken = try await archivedName(read, schema, meta)
            try await run(read,
                "CREATE SCHEMA \(ident(Self.archiveSchema))",
                "CREATE TABLE \(inArchive(taken)) (\"x\" TEXT)",
                "INSERT INTO \(inArchive(taken)) VALUES ('keep')")

            let got = try await archive(url)

            let first = try #require(got.first)
            #expect(first.sourceName == meta, "the meta table is the first relation archived")
            #expect(first.archivedName == "\(taken)_2", "the taken name gets the _2 suffix")
            for r in got.dropFirst() {
                let plain = try await archivedName(read, r.sourceSchema, r.sourceName)
                #expect(r.archivedName == plain, "\(r.sourceSchema).\(r.sourceName) keeps its plain name")
            }
            #expect(try await read("SELECT \"x\" FROM \(inArchive(taken))") == ["keep"],
                    "the pre-existing table keeps its row")
            #expect(try await read("""
                SELECT column_name::text FROM information_schema.columns
                WHERE table_schema = \(lit(Self.archiveSchema)) AND table_name = \(lit(taken)) ORDER BY column_name
                """) == ["x"], "the pre-existing table keeps its columns")
            #expect(try await read(
                "SELECT \"key\" || '|' || \"value\" FROM \(inArchive("\(taken)_2"))")
                    == ["schema_version:persistence-kit|1"],
                    "the moved meta table reads back under its suffixed name")
            let manifest = try await manifestRows(read)
            #expect(manifest.contains("\(schema)|\(meta)|\(taken)_2|r"),
                    "the manifest records the suffixed name: \(manifest)")
        }
    }

    /// A type that is not a relation also holds a name. A domain named like the
    /// archived name of `items` is already in `moot_archive`: moving the table
    /// there under that name would collide with the domain, because a table
    /// brings its row type, which takes the table's name. So `items` gets
    /// `_2`, the domain is untouched, and the moved table reads back its rows.
    /// Without the type check the move fails on the row type.
    @Test(.freshPostgreSQLDatabase) func aTakenTypeNameIsSuffixed() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await PostgreSQLTestDatabase.withStatements(in: url) { read in
            let schema = Self.oldFormSimple
            try await createItems(read, schema: schema, labels: ["alpha", "beta"])
            let taken = try await archivedName(read, schema, "items")
            try await run(read,
                "CREATE SCHEMA \(ident(Self.archiveSchema))",
                "CREATE DOMAIN \(inArchive(taken)) AS TEXT")

            let got = try await archive(url)

            let items = try #require(got.first(where: { $0.sourceName == "items" }), "the items table is archived")
            #expect(items.archivedName == "\(taken)_2", "the name held by a type gets the _2 suffix")
            for r in got where r.sourceName != "items" {
                let plain = try await archivedName(read, r.sourceSchema, r.sourceName)
                #expect(r.archivedName == plain, "\(r.sourceSchema).\(r.sourceName) keeps its plain name")
            }
            #expect(try await read("""
                SELECT t.typtype::text || '|' || t.typname::text FROM pg_type t
                JOIN pg_namespace n ON n.oid = t.typnamespace
                WHERE n.nspname = \(lit(Self.archiveSchema)) AND t.typname = \(lit(taken))
                """) == ["d|\(taken)"], "the domain is untouched: still a domain of that name in moot_archive")
            #expect(try await read("SELECT \"label\" FROM \(inArchive("\(taken)_2")) ORDER BY \"label\"")
                    == ["alpha", "beta"], "the moved table reads back its rows under the suffixed name")
            let manifest = try await manifestRows(read)
            #expect(manifest.contains("\(schema)|items|\(taken)_2|r"),
                    "the manifest records the suffixed name: \(manifest)")
        }
    }

    /// A table brings an array type named `_<table name>` along with its row
    /// type. A domain named `_` + the archived name of `items` is already in
    /// `moot_archive`: moving the table there under that name would collide with
    /// the array type, so the name is taken even though no relation or type
    /// holds it. `items` gets `_2`, the domain is untouched, and the moved table
    /// reads back its rows. Without the array-type check the move fails and the
    /// archive can never finish.
    @Test(.freshPostgreSQLDatabase) func aTakenArrayTypeNameIsSuffixed() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await PostgreSQLTestDatabase.withStatements(in: url) { read in
            let schema = Self.oldFormSimple
            try await createItems(read, schema: schema, labels: ["alpha", "beta"])
            let base = try await archivedName(read, schema, "items")
            let arrayType = "_\(base)"
            try await run(read,
                "CREATE SCHEMA \(ident(Self.archiveSchema))",
                "CREATE DOMAIN \(inArchive(arrayType)) AS TEXT")

            let got = try await archive(url)

            let items = try #require(got.first(where: { $0.sourceName == "items" }), "the items table is archived")
            #expect(items.archivedName == "\(base)_2", "the name whose array type is held gets the _2 suffix")
            #expect(try await read("""
                SELECT t.typtype::text || '|' || t.typname::text FROM pg_type t
                JOIN pg_namespace n ON n.oid = t.typnamespace
                WHERE n.nspname = \(lit(Self.archiveSchema)) AND t.typname = \(lit(arrayType))
                """) == ["d|\(arrayType)"], "the domain is untouched: still a domain of that name in moot_archive")
            #expect(try await read("SELECT \"label\" FROM \(inArchive("\(base)_2")) ORDER BY \"label\"")
                    == ["alpha", "beta"], "the moved table reads back its rows under the suffixed name")
            let manifest = try await manifestRows(read)
            #expect(manifest.contains("\(schema)|items|\(base)_2|r"),
                    "the manifest records the suffixed name: \(manifest)")
        }
    }
}
