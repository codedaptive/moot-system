// ArchiveSchemasFixtures.swift
//
// The name vectors, storage and SQL quoting helpers of PostgreSQLArchiveSchemasTests
// (PostgreSQLArchiveSchemasTests.swift).

@testable import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Foundation
import PersistenceKit
import Testing

extension PostgreSQLArchiveSchemasTests {
    /// The lower-case simple form of an old estate-ID schema name.
    static let oldFormSimple = "pk_0123456789abcdef0123456789abcdef"
    /// The upper-case hyphenated form of an old estate-ID schema name.
    static let oldFormHyphenated = "pk_01234567-89AB-CDEF-0123-456789ABCDEF"

    /// Names the predicate must accept. The mixed-case vectors cover letter
    /// case within each form; the `pk_` prefix is lower-case in both.
    static let accepted = [
        "pk_0123456789abcdef0123456789ABCDEF",
        "pk_01234567-89ab-cdef-0123-456789ABCDEF",
    ]

    /// Names the predicate must leave alone, each with the reason it is not an
    /// estate-ID schema. Every one holds a table, so a wrongly moved name shows.
    static let rejected = [
        // No hex at all.
        "pk_foo",
        // 31 hex digits: one short of the simple form.
        "pk_0123456789abcdef0123456789abcde",
        // 33 hex digits: one over the simple form.
        "pk_0123456789abcdef0123456789abcdef0",
        // The prefix is case-sensitive.
        "PK_0123456789abcdef0123456789abcdef",
        // The estate schema itself.
        "moot",
        // The archive schema itself.
        "moot_archive",
        // 'g' is not a hex digit.
        "pk_01234567-89ab-cdef-0123-456789abcdeg",
    ]

    /// The manifest's columns, as `name type nullability`, in name order.
    static let manifestColumns = [
        "archived_name text NO",
        "relkind text NO",
        "source_name text NO",
        "source_schema text NO",
    ]

    // MARK: - Helpers

    /// The archive schema and the manifest table, as the kit declares them.
    static let archiveSchema = PostgreSQLStorage.archiveSchemaName
    static let manifestTable = PostgreSQLStorage.archiveManifestTableName

    /// The case's admin connection, as `PostgreSQLTestDatabase.withStatements`
    /// hands it out: it runs one statement and returns each row's first column
    /// as text, in the order the query returns them. A query that selects
    /// several values joins them with `|` in the SQL, every one cast to text;
    /// queries that compare sets are sorted by the caller.
    typealias Read = (String) async throws -> [String]

    /// A storage on `url` with a one-connection pool. It is never opened: the
    /// archive needs no open or migrate first.
    func makeStorage(_ url: String) -> PostgreSQLStorage {
        PostgreSQLStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .postgresql(connectionString: url, poolSize: 1)))
    }

    /// The archive entry point, run on a storage that was never opened. The
    /// storage is closed on every path.
    func archive(_ url: String) async throws -> [ArchivedRelation] {
        let storage = makeStorage(url)
        let moved: [ArchivedRelation]
        do {
            moved = try await storage.archiveEstateIDSchemas()
        } catch {
            await storage.close()
            throw error
        }
        await storage.close()
        return moved
    }

    /// `text` as a SQL string literal.
    func lit(_ text: String) -> String { SQLQuoting.stringLiteral(text) }

    /// `name` as a quoted identifier.
    func ident(_ name: String) -> String { SQLQuoting.identifier(name) }

    /// `name` as a quoted identifier inside `moot_archive`.
    func inArchive(_ name: String) -> String {
        "\(ident(Self.archiveSchema)).\(ident(name))"
    }

    /// Runs DDL or DML in order.
    func run(_ read: Read, _ statements: String...) async throws {
        for statement in statements { _ = try await read(statement) }
    }
}
