// PostgreSQLArchiveSchemasTests+Moves.swift
//
// PostgreSQLArchiveSchemasTests: what the archive moves, and that it is idempotent
// (PostgreSQLArchiveSchemasTests.swift holds the suite and its traits).

@testable import PersistenceKitPostgreSQL
import PersistenceKitPostgreSQLTestSupport
import Foundation
import PersistenceKit
import Testing

extension PostgreSQLArchiveSchemasTests {
    /// The gate for the move itself. Two schemas, one per old form, hold the
    /// shapes the move has to get right: a meta table and a data table with a
    /// secondary index (both forms), an identity table (`__ds_pk`, the dataset
    /// shape), and a partitioned table with one partition. `pk_foo` and `moot`
    /// hold tables that must stay as they are.
    @Test(.freshPostgreSQLDatabase) func movesBothOldFormsWithIndexesIdentityAndPartitions() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await PostgreSQLTestDatabase.withStatements(in: url) { read in
            let (a, b) = (Self.oldFormSimple, Self.oldFormHyphenated)
            let (aS, bS) = (ident(a), ident(b))

            // Schema A: the simple form. A meta table with one row, a data table with
            // two rows and a secondary index.
            try await run(read,
                "CREATE SCHEMA \(aS)",
                #"CREATE TABLE \#(aS)."_storagekit_meta" ("key" TEXT PRIMARY KEY, "value" TEXT NOT NULL)"#,
                #"INSERT INTO \#(aS)."_storagekit_meta" VALUES ('schema_version:persistence-kit', '1')"#,
                #"CREATE TABLE \#(aS)."items" ("label" TEXT PRIMARY KEY, "n" BIGINT NOT NULL)"#,
                #"CREATE INDEX "items_n_idx" ON \#(aS)."items" ("n")"#,
                #"INSERT INTO \#(aS)."items" VALUES ('alpha', 1), ('beta', 2)"#)
            // Schema B: the hyphenated form. The same meta and data tables, plus the
            // identity table (one row, so the next identity value is 2) and a
            // partitioned table with one partition and one row.
            try await run(read,
                "CREATE SCHEMA \(bS)",
                #"CREATE TABLE \#(bS)."_storagekit_meta" ("key" TEXT PRIMARY KEY, "value" TEXT NOT NULL)"#,
                #"INSERT INTO \#(bS)."_storagekit_meta" VALUES ('schema_version:persistence-kit', '1')"#,
                #"CREATE TABLE \#(bS)."items" ("label" TEXT PRIMARY KEY, "n" BIGINT NOT NULL)"#,
                #"CREATE INDEX "items_n_idx" ON \#(bS)."items" ("n")"#,
                #"INSERT INTO \#(bS)."items" VALUES ('gamma', 3), ('delta', 4)"#,
                #"""
                CREATE TABLE \#(bS)."ds_items" ("__ds_pk" BIGINT GENERATED ALWAYS AS IDENTITY,
                  "label" TEXT COLLATE "C" NOT NULL, PRIMARY KEY ("__ds_pk"))
                """#,
                #"INSERT INTO \#(bS)."ds_items" ("label") VALUES ('first')"#,
                #"""
                CREATE TABLE \#(bS)."parted" ("k" BIGINT NOT NULL, "v" TEXT, PRIMARY KEY ("k"))
                  PARTITION BY RANGE ("k")
                """#,
                #"CREATE TABLE \#(bS)."parted_p0" PARTITION OF \#(bS)."parted" FOR VALUES FROM (0) TO (100)"#,
                #"INSERT INTO \#(bS)."parted" VALUES (5, 'five')"#)
            // `pk_foo` and `moot` must come through untouched. `moot` is made
            // here, before the storage exists, so the pool's own create finds it.
            try await run(read,
                "CREATE SCHEMA \"pk_foo\"",
                "CREATE TABLE \"pk_foo\".\"keep\" (\"label\" TEXT PRIMARY KEY)",
                "INSERT INTO \"pk_foo\".\"keep\" VALUES ('kept')",
                "CREATE SCHEMA \"moot\"",
                "CREATE TABLE \"moot\".\"estate_rows\" (\"label\" TEXT PRIMARY KEY)",
                "INSERT INTO \"moot\".\"estate_rows\" VALUES ('estate')")

            // What the move must take, read from the server before the call.
            let beforeA = try await relationsIn(read, a)
            let beforeB = try await relationsIn(read, b)
            let kindsB = Set(beforeB.map(\.kind))
            for kind in ["r", "p", "i", "I", "S"] {
                #expect(kindsB.contains(kind), "schema B holds a relation of kind \(kind): \(beforeB)")
            }

            var expected: [ArchivedRelation] = []
            var manifestExpected: [String] = []
            for (schema, relations) in [(a, beforeA), (b, beforeB)] {
                for (name, kind) in relations {
                    let archived = try await archivedName(read, schema, name)
                    manifestExpected.append("\(schema)|\(name)|\(archived)|\(kind)")
                    expected.append(ArchivedRelation(sourceSchema: schema, sourceName: name, archivedName: archived))
                }
            }
            // Sorted by (source schema, source name) in byte order. The two schema
            // names are not in the order their hex digits suggest: the hyphen sorts
            // before the digits.
            expected.sort(by: Self.sourceOrder)
            manifestExpected.sort(by: Self.bytesPrecede)

            let got = try await archive(url)

            #expect(got == expected, "one entry per relation moved, sorted by (source schema, source name)")

            // The source schemas are emptied and still exist; pk_foo and moot are as they were.
            for schema in [a, b] {
                #expect(try await relationsIn(read, schema).isEmpty, "\(schema) holds no relations after the move")
                #expect(try await schemaExists(read, schema), "\(schema) still exists")
            }
            #expect(try await read("SELECT \"label\" FROM \"pk_foo\".\"keep\"") == ["kept"])
            #expect(try await read("SELECT \"label\" FROM \"moot\".\"estate_rows\"") == ["estate"])

            // The archive holds exactly the moved relations, plus the manifest and its key index.
            let archiveNames = try await relationsIn(read, Self.archiveSchema)
                .map(\.name)
                .filter { !$0.hasPrefix(Self.manifestTable) }
                .sorted(by: Self.bytesPrecede)
            let movedNames = got.map(\.archivedName).sorted(by: Self.bytesPrecede)
            #expect(archiveNames == movedNames, "nothing but the moved relations lands in moot_archive")

            // The manifest: one row per moved relation, with the source relkind.
            let manifest = try await manifestRows(read).sorted(by: Self.bytesPrecede)
            #expect(manifest == manifestExpected, "manifest rows match the return value")
            let columns = try await read("""
                SELECT column_name::text || ' ' || data_type::text || ' ' ||
                  CASE WHEN is_nullable = 'YES' THEN 'YES' ELSE 'NO' END
                FROM information_schema.columns
                WHERE table_schema = \(lit(Self.archiveSchema)) AND table_name = \(lit(Self.manifestTable))
                ORDER BY column_name
                """)
            #expect(columns == Self.manifestColumns, "the manifest has the declared columns")
            let key = try await read("""
                SELECT pg_get_constraintdef(k.oid) FROM pg_constraint k
                JOIN pg_class r ON r.oid = k.conrelid JOIN pg_namespace n ON n.oid = r.relnamespace
                WHERE n.nspname = \(lit(Self.archiveSchema)) AND r.relname = \(lit(Self.manifestTable))
                  AND k.contype = 'p'
                """)
            #expect(key == ["PRIMARY KEY (archived_name)"], "the manifest is keyed by archived name")

            // Each relation reads back under its archived name.
            func archived(_ schema: String, _ name: String) throws -> String {
                let relation = try #require(
                    got.first(where: { $0.sourceSchema == schema && $0.sourceName == name }),
                    "\(schema).\(name) was not archived")
                return relation.archivedName
            }
            let itemsA = try archived(a, "items")
            let metaA = try archived(a, "_storagekit_meta")
            let itemsB = try archived(b, "items")
            let metaB = try archived(b, "_storagekit_meta")
            #expect(try await read("""
                SELECT "label" || '|' || "n"::text FROM \(inArchive(itemsA)) ORDER BY "label"
                """) == ["alpha|1", "beta|2"])
            #expect(try await read("""
                SELECT "key" || '|' || "value" FROM \(inArchive(metaA))
                """) == ["schema_version:persistence-kit|1"])
            #expect(try await read("""
                SELECT "label" || '|' || "n"::text FROM \(inArchive(itemsB)) ORDER BY "label"
                """) == ["delta|4", "gamma|3"])
            #expect(try await read("""
                SELECT "key" || '|' || "value" FROM \(inArchive(metaB))
                """) == ["schema_version:persistence-kit|1"])

            // Indexes follow their table: the moved data table keeps its primary key and its secondary index.
            #expect(try await read("""
                SELECT count(*)::text FROM pg_index i JOIN pg_class t ON t.oid = i.indrelid
                JOIN pg_namespace n ON n.oid = t.relnamespace
                WHERE n.nspname = \(lit(Self.archiveSchema)) AND t.relname = \(lit(itemsB))
                """) == ["2"], "the primary key and the secondary index both moved with the table")

            // The identity table: the sequence moved with its table, so an insert takes the next value.
            let dsItems = try archived(b, "ds_items")
            #expect(try await read(
                "INSERT INTO \(inArchive(dsItems)) (\"label\") VALUES ('second') RETURNING \"__ds_pk\"::text") == ["2"],
                "the identity sequence continues after the moved row")

            // The partitioned table: its partition moved too, so a row routed through the parent lands in it.
            let parted = try archived(b, "parted")
            let part = try archived(b, "parted_p0")
            try await run(read, "INSERT INTO \(inArchive(parted)) (\"k\", \"v\") VALUES (6, 'six')")
            #expect(try await read(
                "SELECT \"k\"::text || '|' || \"v\" FROM \(inArchive(parted)) ORDER BY \"k\"") == ["5|five", "6|six"],
                "the moved parent reads its partition's rows")
            #expect(try await read("SELECT count(*)::text FROM \(inArchive(part))") == ["2"],
                    "the routed row landed in the moved partition")
        }
    }

    /// A second run finds nothing to move: it returns nothing, and the manifest
    /// and the archived data are as the first run left them.
    @Test(.freshPostgreSQLDatabase) func archiveIsIdempotent() async throws {
        guard let url = PostgreSQLTestDatabase.url else { return }
        try await PostgreSQLTestDatabase.withStatements(in: url) { read in
            try await createItems(read, schema: Self.oldFormSimple, labels: ["alpha", "beta"])

            let first = try await archive(url)
            #expect(!first.isEmpty, "the first run moves the schema's relations")
            let manifestBefore = try await manifestRows(read)
            let items = try await archivedName(read, Self.oldFormSimple, "items")

            let second = try await archive(url)

            #expect(second.isEmpty, "a second run moves nothing: \(second)")
            #expect(try await manifestRows(read) == manifestBefore, "the manifest is unchanged")
            #expect(try await read("SELECT \"label\" FROM \(inArchive(items)) ORDER BY \"label\"") == ["alpha", "beta"],
                    "the archived rows are still there")
        }
    }
}
