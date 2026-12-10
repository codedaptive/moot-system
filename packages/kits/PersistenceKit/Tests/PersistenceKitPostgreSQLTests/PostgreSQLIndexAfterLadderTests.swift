// PostgreSQLIndexAfterLadderTests.swift
//
// PostgreSQL: declared indices are created after the migration ladder. The live cases run on
// POSTGRES_TEST_URL, each on a database of its own (`.freshPostgreSQLDatabase`).

@testable import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Foundation
import PersistenceKit
import Testing

// MARK: - Indices are created after the migration ladder

/// A declared index is created only after the ladder has run, so an index whose
/// predicate names a column a ladder hop adds opens on PostgreSQL. Creating it
/// before the hop fails the open with "column does not exist". The fixture
/// reproduces CorpusKit's CorpusIndexStateStore; PersistenceKit's tests do not
/// import CorpusKit.
@Suite("PostgreSQL: indices are created after the migration ladder")
struct PostgreSQLIndexAfterLadderTests {

    private static let kitID = "pk_index_after_ladder_swift"
    private static let table = "pk_ial_state_swift"
    private static let indexName = "idx_pk_ial_swift_shared_rows_retained"
    /// The per-kit version key the ladder writes to `_storagekit_meta`.
    private static let versionKey = "schema_version:pk_index_after_ladder_swift"

    /// v1: the table as it shipped, before the bitmap column existed.
    private static let v1 = SchemaDeclaration(kitID: kitID, version: 1, tables: [
        TableDeclaration(name: table, columns: [.text("content_id"), .text("payload")],
                         primaryKey: ["content_id"]),
    ])

    /// v2: the bitmap column arrives through the 1->2 hop. `indices` is the
    /// declared index list, so the same version can be opened with or without
    /// the index.
    private static func v2(indices: [IndexDeclaration] = []) -> SchemaDeclaration {
        SchemaDeclaration(kitID: kitID, version: 2, tables: [
            TableDeclaration(name: table,
                             columns: [.text("content_id"), .text("payload"), .bitmap("operational_bitmap")],
                             primaryKey: ["content_id"]),
        ], indices: indices, migrations: [
            Migration(fromVersion: 1, toVersion: 2, operations: [
                .addColumn(table: table, column: .bitmap("operational_bitmap")),
            ]),
        ])
    }

    /// The index's partial predicate, over the column the 1->2 hop adds.
    private static let indexDeclaration = IndexDeclaration(
        name: indexName, table: table, columns: ["content_id"],
        predicate: .bitmaskAll(Column(table: table, name: "operational_bitmap"), mask: 65537))

    private func makeStorage(_ url: String, estateID: UUID = UUID()) -> PostgreSQLStorage {
        PostgreSQLStorage(configuration: EstateConfiguration(
            estateID: estateID, backend: .postgresql(connectionString: url, poolSize: 1)))
    }

    /// Drop the fixture's table and its version key so a rerun against a database
    /// that already holds them starts clean. The `.freshPostgreSQLDatabase` trait
    /// gives each case an empty database, so this does nothing there; it keeps the
    /// fixture rerunnable against a shared database. The meta table may not exist
    /// yet on an empty database, so the delete is guarded.
    private static func resetFixture(in url: String) async throws {
        let schema = PostgreSQLStorage.estateSchemaName
        _ = try await PostgreSQLTestDatabase.strings(
            "DROP TABLE IF EXISTS \"\(schema)\".\"\(table)\"", in: url)
        _ = try await PostgreSQLTestDatabase.strings("""
            DO $$ BEGIN
              IF to_regclass('"\(schema)"."_storagekit_meta"') IS NOT NULL THEN
                DELETE FROM "\(schema)"."_storagekit_meta" WHERE "key" = '\(versionKey)';
              END IF;
            END $$
            """, in: url)
    }

    /// Open with v1, write a row, close; open v2 with the index over that estate.
    /// The open must succeed (the index is created after the hop that adds its
    /// column), the row must survive with the default bitmap, and a reopen at
    /// version 2 must keep the index.
    @Test(.freshPostgreSQLDatabase) func indexOverALadderColumnOpensOnAV1EstateAndSurvivesReopen() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await Self.resetFixture(in: url)
        let schema = PostgreSQLStorage.estateSchemaName

        let first = makeStorage(url)
        do {
            try await first.open(schema: Self.v1)
            _ = try await first.rowStore.insert(
                table: Self.table, values: ["content_id": .text("c1"), "payload": .text("p")])
        } catch {
            await first.close()
            throw error
        }
        await first.close()

        // The open's error is kept rather than thrown, so the catalog checks
        // below still report what the estate holds when the open fails.
        let upgraded = makeStorage(url)
        var openFailure: (any Error)?
        do {
            try await upgraded.open(schema: Self.v2(indices: [Self.indexDeclaration]))
        } catch {
            openFailure = error
        }
        await upgraded.close()
        #expect(openFailure == nil,
                "opening v2 over a v1 estate must succeed: \(openFailure.map { "\($0)" } ?? "none")")

        let columns = try await PostgreSQLTestDatabase.strings("""
            SELECT column_name::text FROM information_schema.columns
            WHERE table_schema = '\(schema)' AND table_name = '\(Self.table)'
              AND column_name = 'operational_bitmap'
            """, in: url)
        #expect(columns == ["operational_bitmap"], "the 1->2 hop added operational_bitmap")

        let indexDefs = try await PostgreSQLTestDatabase.strings("""
            SELECT indexdef FROM pg_indexes
            WHERE schemaname = '\(schema)' AND indexname = '\(Self.indexName)'
            """, in: url)
        #expect(indexDefs.count == 1, "the declared index exists after open: \(indexDefs)")
        #expect(indexDefs.first?.contains("operational_bitmap") == true,
                "the index definition names the new column: \(indexDefs)")

        // `try?`: when the open failed, the column does not exist and this query
        // would throw, ending the test before the assertions above are reported.
        let kept = try? await PostgreSQLTestDatabase.strings("""
            SELECT "content_id"::text || '|' || "operational_bitmap"::text
            FROM "\(schema)"."\(Self.table)" ORDER BY 1
            """, in: url)
        #expect(kept == ["c1|0"], "the v1 row survives the hop with the default bitmap")

        let reopened = makeStorage(url)
        var reopenFailure: (any Error)?
        do {
            try await reopened.open(schema: Self.v2(indices: [Self.indexDeclaration]))
        } catch {
            reopenFailure = error
        }
        await reopened.close()
        #expect(reopenFailure == nil,
                "reopening v2 must succeed: \(reopenFailure.map { "\($0)" } ?? "none")")

        let reopenDefs = try await PostgreSQLTestDatabase.strings("""
            SELECT indexdef FROM pg_indexes
            WHERE schemaname = '\(schema)' AND indexname = '\(Self.indexName)'
            """, in: url)
        #expect(reopenDefs.count == 1, "the index is still present after a reopen: \(reopenDefs)")
    }

    /// A v2 estate opened first without the index gains the declared index on a
    /// reopen at version 2. That reopen takes the path that runs no hop, so the
    /// index must be created there too.
    @Test(.freshPostgreSQLDatabase) func reopenAtCurrentVersionCreatesAnIndexTheFirstOpenDidNotDeclare() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await Self.resetFixture(in: url)
        let schema = PostgreSQLStorage.estateSchemaName

        let first = makeStorage(url)
        do {
            try await first.open(schema: Self.v2())
        } catch {
            await first.close()
            throw error
        }
        await first.close()

        let second = makeStorage(url)
        var reopenFailure: (any Error)?
        do {
            try await second.open(schema: Self.v2(indices: [Self.indexDeclaration]))
        } catch {
            reopenFailure = error
        }
        await second.close()
        #expect(reopenFailure == nil,
                "reopening v2 must succeed: \(reopenFailure.map { "\($0)" } ?? "none")")

        let indexDefs = try await PostgreSQLTestDatabase.strings("""
            SELECT indexdef FROM pg_indexes
            WHERE schemaname = '\(schema)' AND indexname = '\(Self.indexName)'
            """, in: url)
        #expect(indexDefs.count == 1, "the reopen creates the declared index: \(indexDefs)")
    }
}
