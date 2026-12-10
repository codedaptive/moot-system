// PostgreSQLArchiveSchemasTests+FailureAndRecreate.swift
//
// PostgreSQLArchiveSchemasTests: a failed archive moves nothing, and a recreated schema is
// archived with a suffix
// (PostgreSQLArchiveSchemasTests.swift holds the suite and its traits).

@testable import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Foundation
import PersistenceKit
import Testing

extension PostgreSQLArchiveSchemasTests {
    /// The archive is all or nothing. A manifest row already holds the base
    /// archived name of `items` although no relation has that name (the
    /// taken-name check does not read the manifest), so the archive renames and
    /// moves every relation and then fails on the manifest's primary key. The
    /// failure comes back as a backend error whose message starts with
    /// `archive: `, every relation is still in its source schema under its
    /// original name with its rows, the archive schema holds nothing but the
    /// manifest, and the manifest holds only the row that was there.
    @Test(.freshPostgreSQLDatabase) func aFailedArchiveMovesNothing() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await PostgreSQLTestDatabase.withStatements(in: url) { read in
            let schema = Self.oldFormSimple
            try await createItems(read, schema: schema, labels: ["alpha", "beta"])
            let before = try await relationsIn(read, schema)
            #expect(before.count >= 2, "the items table and its key index: \(before)")
            let base = try await archivedName(read, schema, "items")
            // The archive and its manifest as the archive itself creates them, with
            // one row that takes the base name of `items`.
            try await run(read,
                "CREATE SCHEMA \(ident(Self.archiveSchema))",
                """
                CREATE TABLE \(inArchive(Self.manifestTable)) ("archived_name" TEXT PRIMARY KEY,
                  "source_schema" TEXT NOT NULL, "source_name" TEXT NOT NULL, "relkind" TEXT NOT NULL)
                """,
                "INSERT INTO \(inArchive(Self.manifestTable)) VALUES (\(lit(base)), 'pk_elsewhere', 'gone', 'r')")
            let manifestBefore = try await manifestRows(read)
            #expect(manifestBefore == ["pk_elsewhere|gone|\(base)|r"], "the setup manifest holds one row")
            let archiveBefore = try await relationsIn(read, Self.archiveSchema)

            var failure: StorageError?
            do {
                _ = try await archive(url)
            } catch let error as StorageError {
                failure = error
            }

            guard case let .backendError(underlying)? = failure else {
                Issue.record("expected a backend error, got \(String(describing: failure))")
                return
            }
            #expect(underlying.hasPrefix("archive: "), "the error names the archive: \(underlying)")
            #expect(underlying.contains(Self.manifestTable), "the failure is the manifest's key: \(underlying)")
            let after = try await relationsIn(read, schema)
            #expect(after.map(\.name) == before.map(\.name) && after.map(\.kind) == before.map(\.kind),
                    "every relation is back under its original name: \(after)")
            let archiveAfter = try await relationsIn(read, Self.archiveSchema)
            #expect(archiveAfter.map(\.name) == archiveBefore.map(\.name),
                    "nothing was left in moot_archive but the manifest and its key index: \(archiveAfter)")
            #expect(try await read("SELECT \"label\" || '|' || \"n\"::text FROM \(ident(schema)).\"items\" ORDER BY \"label\"")
                    == ["alpha|1", "beta|2"], "the table keeps its rows in place")
            #expect(try await manifestRows(read) == manifestBefore, "the manifest holds only the row that was there")
        }
    }

    /// A schema re-created after an archive run is archived again, and its
    /// relations get `_2`: the names the first run took are still held in the
    /// archive, and the first run's tables are untouched.
    @Test(.freshPostgreSQLDatabase) func aSchemaRecreatedAfterAnArchiveIsArchivedWithASuffix() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await PostgreSQLTestDatabase.withStatements(in: url) { read in
            let schema = Self.oldFormSimple
            try await createItems(read, schema: schema, labels: ["alpha", "beta"])
            let first = try await archive(url)
            #expect(first.count == 2, "the items table and its key index: \(first)")
            let items = try await archivedName(read, schema, "items")

            // The schema is empty but still exists. Re-create its items table, with one row.
            try await run(read,
                "CREATE TABLE \(ident(schema)).\"items\" (\"label\" TEXT PRIMARY KEY, \"n\" BIGINT NOT NULL)",
                "INSERT INTO \(ident(schema)).\"items\" VALUES ('again', 9)")

            let second = try await archive(url)

            #expect(second.count == 2, "the re-created items table and its key index: \(second)")
            for r in second {
                let plain = try await archivedName(read, r.sourceSchema, r.sourceName)
                #expect(r.archivedName == "\(plain)_2", "\(r.sourceSchema).\(r.sourceName) gets the suffix")
            }
            #expect(try await read(
                "SELECT \"label\" || '|' || \"n\"::text FROM \(inArchive(items)) ORDER BY \"label\"")
                    == ["alpha|1", "beta|2"], "the first run's table is untouched")
            #expect(try await read("SELECT \"label\" FROM \(inArchive("\(items)_2"))") == ["again"],
                    "the re-created table sits beside it under the suffixed name")
        }
    }
}
