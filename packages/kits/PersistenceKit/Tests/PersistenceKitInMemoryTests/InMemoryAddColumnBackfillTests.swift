// InMemoryAddColumnBackfillTests.swift
//
// K-421: an InMemory migration's addColumn backfills existing rows as SQLite does
// (PERSISTENCEKIT_SPEC I-7b). A column that is NOT nullable with a renderable default
// (Bool, Int, Bitmap, Float, Text, Uuid, Hlc) is written into every existing row. A
// nullable column touches no row, so an old row has no key for it and reads NULL. A NOT
// NULL column with no default, or with a default of another kind (Null, Timestamp, Blob,
// Json, Fingerprint, Array), refuses the hop with migrationFailed on a populated table and
// succeeds on an empty one. A column the declaration already has is skipped, and its rows
// are untouched.
//
// Every test goes through public entry points only: open(schema:) at version 1,
// rowStore.insert, migrate(to:) and rowStore.query. Nothing sleeps.

import Foundation
import Testing
import SubstrateTypes
import PersistenceKit
import PersistenceKitInMemory

@Suite("InMemory addColumn backfills existing rows (K-421)")
struct InMemoryAddColumnBackfillTests {

    private static let kitID = "AddColumnBackfillInMemory"
    private static let table = "items"

    /// The `items` table: `id` (primary key) and `name`, then `columns`.
    private static func items(_ columns: [ColumnDeclaration] = []) -> TableDeclaration {
        TableDeclaration(
            name: table,
            columns: [.uuid("id"), .text("name")] + columns,
            primaryKey: ["id"]
        )
    }

    /// Version 2 of `items`: one migration from version 1 that adds each column in
    /// `added`, in order. The declared layout carries the same columns.
    private static func v2Schema(added: [ColumnDeclaration]) -> SchemaDeclaration {
        SchemaDeclaration(
            kitID: kitID,
            version: 2,
            tables: [items(added)],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: added.map {
                SchemaOperation.addColumn(table: table, column: $0)
            })]
        )
    }

    /// An InMemory estate opened at version 1, with `items` carrying `extra` columns and
    /// one row per entry of `rows` (each row gets a fresh `id`). Returns the storage and
    /// the row ids in insertion order.
    private func openV1(
        extra: [ColumnDeclaration] = [],
        rows: [[String: TypedValue]] = [["name": .text("a")], ["name": .text("b")]]
    ) async throws -> (storage: InMemoryStorage, ids: [UUID]) {
        let storage = InMemoryStorage(configuration: EstateConfiguration(
            estateID: UUID(), backend: .inMemory
        ))
        try await storage.open(schema: SchemaDeclaration(
            kitID: Self.kitID, version: 1, tables: [Self.items(extra)]
        ))
        var ids: [UUID] = []
        for values in rows {
            let id = UUID()
            var full = values
            full["id"] = .uuid(id)
            _ = try await storage.rowStore.insert(table: Self.table, values: full)
            ids.append(id)
        }
        return (storage, ids)
    }

    /// The `items` row `id` as `storage` reads it, or nil when the row is absent.
    private func row(_ storage: InMemoryStorage, _ id: UUID) async throws -> StorageRow? {
        try await storage.rowStore.query(
            table: Self.table,
            where: .eq(Column(table: Self.table, name: "id"), .uuid(id)),
            orderBy: [], limit: 1, offset: nil
        ).first
    }

    /// The row `id`, which must still exist after the migration under test.
    private func survivingRow(_ storage: InMemoryStorage, _ id: UUID) async throws -> StorageRow {
        let found = try await row(storage, id)
        return try #require(found, "row \(id) must survive the migration")
    }

    /// The error `migrate(to:)` throws, or nil when the migration succeeds.
    private func migrationError(
        _ storage: InMemoryStorage, to schema: SchemaDeclaration
    ) async -> (any Error)? {
        do {
            try await storage.migrate(to: schema)
            return nil
        } catch {
            return error
        }
    }

    /// Asserts that the hop to version 2 is refused twice on a populated table.
    /// Each attempt throws `migrationFailed` at version 2, naming the table, column,
    /// "NOT NULL" and "no default". Both versions stay at 1, and no row carries
    /// `column`. Refusing the retry proves the column was not declared.
    private func expectRefusedHop(
        _ storage: InMemoryStorage,
        ids: [UUID],
        column: String,
        schema: SchemaDeclaration
    ) async throws {
        for attempt in 1...2 {
            let thrown = try #require(
                await migrationError(storage, to: schema),
                "attempt \(attempt): migrate must refuse NOT NULL column \(column) with no usable default on a populated table"
            )
            let failure = try #require(thrown as? StorageError, "migrate must throw a StorageError, got \(thrown)")
            guard case .migrationFailed(let version, let reason) = failure else {
                Issue.record("migrate must throw migrationFailed, got \(failure)")
                return
            }
            #expect(version == 2, "the refused hop is the 1 to 2 hop")
            #expect(reason.contains(Self.table), "the reason names the table (\(reason))")
            #expect(reason.contains(column), "the reason names the column (\(reason))")
            #expect(reason.contains("NOT NULL"), "the reason says NOT NULL (\(reason))")
            #expect(reason.contains("no default"), "the reason says no default (\(reason))")
            #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 1,
                    "the kit schema version stays at the last committed hop")
            #expect(try await storage.currentSchemaVersion() == 1,
                    "the global schema version stays at the last committed hop")
            for id in ids {
                let stored = try await survivingRow(storage, id)
                #expect(stored[column] == nil, "row \(id) must not carry the refused column \(column)")
            }
        }
    }

    // MARK: - Backfill of a NOT NULL column with a renderable default

    /// A NOT NULL int with default 7 is written into both rows that existed before the hop.
    @Test("NOT NULL int with a default backfills every existing row")
    func addColumnNotNullIntDefaultBackfillsOldRows() async throws {
        let (storage, ids) = try await openV1()
        let score = ColumnDeclaration(name: "score", type: .int, defaultValue: .int(7))
        try await storage.migrate(to: Self.v2Schema(added: [score]))
        for id in ids {
            let stored = try await survivingRow(storage, id)
            #expect(stored["score"] == .int(7), "row \(id) reads the default the hop wrote")
        }
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 2)
        #expect(try await storage.currentSchemaVersion() == 2)
        await storage.close()
    }

    /// One hop adds a NOT NULL column of each renderable kind. Every old row reads the
    /// declared default for each kind.
    @Test("one hop adds NOT NULL columns of every renderable kind, and each old row reads the defaults")
    func addColumnNotNullDefaultsBackfillEachKind() async throws {
        let ref = try #require(UUID(uuidString: "4B1D2F3A-0421-4C5E-8F60-000000000421"))
        let clock = HLC(physicalTime: 1_700_000_000_000, logicalCount: 4, nodeID: 21)
        let added = [
            ColumnDeclaration(name: "label", type: .text, defaultValue: .text("x")),
            ColumnDeclaration(name: "flag", type: .bool, defaultValue: .bool(true)),
            ColumnDeclaration(name: "weight", type: .float, defaultValue: .float(0.5)),
            ColumnDeclaration(name: "mask", type: .bitmap, defaultValue: .bitmap(5)),
            ColumnDeclaration(name: "ref", type: .uuid, defaultValue: .uuid(ref)),
            ColumnDeclaration(name: "clock", type: .hlc, defaultValue: .hlc(clock)),
        ]
        let (storage, ids) = try await openV1()
        try await storage.migrate(to: Self.v2Schema(added: added))
        for id in ids {
            let stored = try await survivingRow(storage, id)
            #expect(stored["label"] == .text("x"), "row \(id): label reads its text default")
            #expect(stored["flag"] == .bool(true), "row \(id): flag reads its bool default")
            #expect(stored["weight"] == .float(0.5), "row \(id): weight reads its float default")
            #expect(stored["mask"] == .bitmap(5), "row \(id): mask reads its bitmap default")
            #expect(stored["ref"] == .uuid(ref), "row \(id): ref reads its uuid default")
            #expect(stored["clock"] == .hlc(clock), "row \(id): clock reads its hlc default")
        }
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 2)
        #expect(try await storage.currentSchemaVersion() == 2)
        await storage.close()
    }

    // MARK: - Refusal of a NOT NULL column with no usable default on a populated table

    /// A NOT NULL int with no default has no value to write into the existing rows, so
    /// the hop is refused. The column is not declared and the schema stays at version 1.
    @Test("NOT NULL int with no default refuses the hop on a populated table")
    func addColumnNotNullWithoutDefaultFailsOnPopulatedTable() async throws {
        let (storage, ids) = try await openV1()
        let req = ColumnDeclaration(name: "req", type: .int)
        try await expectRefusedHop(storage, ids: ids, column: "req", schema: Self.v2Schema(added: [req]))
        await storage.close()
    }

    /// A timestamp default is not one of the kinds SQLite renders for a backfill, and
    /// InMemory treats it as no default, so the hop is refused on a populated table.
    @Test("NOT NULL timestamp with a default refuses the hop on a populated table")
    func addColumnNotNullTimestampDefaultFailsOnPopulatedTable() async throws {
        let (storage, ids) = try await openV1()
        let at = ColumnDeclaration(
            name: "at", type: .timestamp,
            defaultValue: .timestamp(Date(timeIntervalSince1970: 1_700_000_000))
        )
        try await expectRefusedHop(storage, ids: ids, column: "at", schema: Self.v2Schema(added: [at]))
        await storage.close()
    }

    // MARK: - Regression guards: nullable columns and the empty-table and present-column cases

    /// A nullable column touches no row, even with a default. The old rows have no key for
    /// `opt` (default 9) or `bits` (constructor default 0), so they read NULL.
    @Test("nullable columns, with or without a default, leave every old row with no key")
    func addColumnNullableWithDefaultLeavesOldRowsNull() async throws {
        let (storage, ids) = try await openV1()
        let opt = ColumnDeclaration(name: "opt", type: .int, nullable: true, defaultValue: .int(9))
        let bits = ColumnDeclaration.bitmap("bits", nullable: true)
        try await storage.migrate(to: Self.v2Schema(added: [opt, bits]))
        for id in ids {
            let stored = try await survivingRow(storage, id)
            #expect(stored["opt"] == nil, "row \(id): the nullable int reads NULL, not its default 9")
            #expect(stored["bits"] == nil, "row \(id): the nullable bitmap reads NULL, not its default 0")
        }
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 2)
        #expect(try await storage.currentSchemaVersion() == 2)
        await storage.close()
    }

    /// A nullable text column with no default leaves every old row with no key.
    @Test("a nullable text column with no default leaves every old row with no key")
    func addColumnNullableWithoutDefaultLeavesOldRowsNull() async throws {
        let (storage, ids) = try await openV1()
        try await storage.migrate(to: Self.v2Schema(added: [.text("note", nullable: true)]))
        for id in ids {
            let stored = try await survivingRow(storage, id)
            #expect(stored["note"] == nil, "row \(id): the nullable text reads NULL")
        }
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 2)
        #expect(try await storage.currentSchemaVersion() == 2)
        await storage.close()
    }

    /// With no rows, the NOT NULL column with no default is declared and the hop commits.
    @Test("NOT NULL int with no default succeeds on an empty table")
    func addColumnNotNullWithoutDefaultSucceedsOnEmptyTable() async throws {
        let (storage, _) = try await openV1(rows: [])
        let req = ColumnDeclaration(name: "req", type: .int)
        try await storage.migrate(to: Self.v2Schema(added: [req]))
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 2,
                "the hop commits, so the schema version is 2")
        #expect(try await storage.currentSchemaVersion() == 2)
        await storage.close()
    }

    /// `score` already exists at version 1, so the hop's addColumn is skipped and the row
    /// keeps its own value. The NOT NULL default 7 is not written.
    @Test("a column the declaration already has is skipped and its rows are untouched")
    func addColumnPresentColumnLeavesRowsUntouched() async throws {
        let (storage, ids) = try await openV1(
            extra: [ColumnDeclaration(name: "score", type: .int)],
            rows: [["name": .text("a"), "score": .int(3)]]
        )
        let score = ColumnDeclaration(name: "score", type: .int, defaultValue: .int(7))
        try await storage.migrate(to: Self.v2Schema(added: [score]))
        for id in ids {
            let stored = try await survivingRow(storage, id)
            #expect(stored["score"] == .int(3), "row \(id) keeps its own score, not the hop's default 7")
        }
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 2)
        #expect(try await storage.currentSchemaVersion() == 2)
        await storage.close()
    }
}
