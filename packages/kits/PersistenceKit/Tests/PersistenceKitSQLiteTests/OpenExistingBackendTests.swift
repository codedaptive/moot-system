// OpenExistingBackendTests.swift
//
// Read-only registration (`openExisting(schema:)`) on SQLite. The legacy layout is
// created by a `.custom` hop, and one row is inserted by a second hop. Kit `legacy`
// is then stamped at the version under test. A second store over the same file calls
// `openExisting` with a declaration of that layout, and must register it without any
// DDL, any ledger write, or any new `_storagekit_*` table.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

@Suite(.persistenceScratchDirectory)
struct OpenExistingSQLiteTests {

    /// Every native type emitted by open is accepted by a second storage's
    /// read-only registration of the same declaration.
    @Test func openExistingAcceptsEveryColumnTypeCreatedByOpen() async throws {
        let url = PersistenceScratchDirectory.url("all-types.sqlite")
        let types: [ColumnType] = [
            .uuid, .bitmap, .text, .timestamp, .float, .int, .bool, .blob, .json, .hlc, .fingerprint,
        ]
        let schema = SchemaDeclaration(kitID: "all_types", version: 1, tables: [
            TableDeclaration(name: "all_types", columns: types.map {
                ColumnDeclaration(name: "value_\($0.rawValue)", type: $0)
            }, primaryKey: ["value_uuid"]),
        ])
        let setup = try makePlaintextSQLiteStorage(url)
        try await setup.open(schema: schema)
        await setup.close()

        let storage = try makePlaintextSQLiteStorage(url)
        let before = try openExistingTableList(at: url)
        try await storage.openExisting(schema: schema)
        #expect(try openExistingTableList(at: url) == before)
        await storage.close()
    }

    /// A missing ledger reads as version zero, without creating it. A positive
    /// declared version therefore requires migration, rather than a backend error.
    @Test(arguments: [0, 1]) func openExistingWithoutLedgerUsesVersionZero(version: Int) async throws {
        let url = PersistenceScratchDirectory.url("no-ledger.sqlite")
        try executeRawFixtureSQL(openExistingCreateLegacy, at: url)
        let storage = try makePlaintextSQLiteStorage(url)
        let before = try openExistingTableList(at: url)
        #expect(!before.contains("_storagekit_migrations"))
        let error = await thrownStorageError {
            try await storage.openExisting(schema: SchemaDeclaration(
                kitID: "k", version: version, tables: version == 0 ? [] : [openExistingLegacyTable]))
        }
        if version == 0 {
            #expect(error == nil)
        } else {
            #expect(error == .constraintViolation(detail: "frozen schema requires migration: k"))
        }
        #expect(try openExistingTableList(at: url) == before)
        await storage.close()
    }

    /// A malformed ledger is not absence: errors reading it must propagate.
    @Test func openExistingDoesNotTreatBrokenLedgerAsVersionZero() async throws {
        let url = PersistenceScratchDirectory.url("broken-ledger.sqlite")
        try executeRawFixtureSQL("CREATE TABLE _storagekit_migrations (kit_id TEXT PRIMARY KEY)", at: url)
        let storage = try makePlaintextSQLiteStorage(url)
        let error = await thrownStorageError {
            try await storage.openExisting(schema: SchemaDeclaration(kitID: "k", version: 0, tables: []))
        }
        guard case .backendError = error else {
            Issue.record("expected the malformed ledger read to throw backendError, got \(String(describing: error))")
            await storage.close()
            return
        }
        await storage.close()
    }

    /// SQLite stores text in an INTEGER column as text. A ledger version that
    /// is not an integer is a read error, not version zero and not a stored
    /// version that requires migration, whatever version the declaration names.
    @Test(arguments: [0, 1]) func openExistingRejectsANonIntegerLedgerVersion(version: Int) async throws {
        let url = PersistenceScratchDirectory.url("corrupt-ledger-version.sqlite")
        try executeRawFixtureSQL("""
            CREATE TABLE _storagekit_migrations (kit_id TEXT PRIMARY KEY, version INTEGER);
            INSERT INTO _storagekit_migrations VALUES ('k', 'not-an-integer');
            """, at: url)
        let storage = try makePlaintextSQLiteStorage(url)
        let error = await thrownStorageError {
            try await storage.openExisting(schema: SchemaDeclaration(kitID: "k", version: version, tables: []))
        }
        guard case .backendError(let underlying) = error else {
            Issue.record("expected the non-integer ledger version to throw backendError, got \(String(describing: error))")
            await storage.close()
            return
        }
        #expect(underlying.contains("version"))
        #expect(underlying.contains("not an integer"))
        await storage.close()
    }

    /// Only a table named `_storagekit_migrations` is a ledger. A view of that
    /// name is a missing ledger, so the kit is at version zero.
    @Test func openExistingTreatsALedgerViewAsAMissingLedger() async throws {
        let url = PersistenceScratchDirectory.url("ledger-view.sqlite")
        try executeRawFixtureSQL(
            "CREATE VIEW _storagekit_migrations AS SELECT 'k' AS kit_id, 1 AS version", at: url)
        let storage = try makePlaintextSQLiteStorage(url)
        let error = await thrownStorageError {
            try await storage.openExisting(schema: SchemaDeclaration(kitID: "k", version: 1, tables: []))
        }
        #expect(error == .constraintViolation(detail: "frozen schema requires migration: k"))
        await storage.close()
    }

    /// The transaction first applies an unrelated kit. It may also publish a
    /// declaration for legacy before openExisting replaces it. A timestamp read
    /// after rollback distinguishes the registration from undeclared TEXT decoding.
    @Test(arguments: Application.allCases, [false, true])
    func openExistingRegistrationSurvivesTransactionRollback(application: Application, otherTask: Bool) async throws {
        for priorType: ColumnType? in [nil, .text, .timestamp] {
            let url = PersistenceScratchDirectory.url("rollback-\(String(describing: priorType)).sqlite")
            let made = "2024-01-02T03:04:05.000Z"
            let expectedDate = try #require(ISO8601.date(from: made))
            let setup = try makePlaintextSQLiteStorage(url)
            try await setup.open(schema: SchemaDeclaration(kitID: "legacy", version: 1, tables: [], migrations: [
                Migration(fromVersion: 0, toVersion: 1, operations: [
                    .custom(sqlite: "CREATE TABLE legacy (id TEXT PRIMARY KEY, made TEXT); "
                        + "INSERT INTO legacy VALUES ('row-1', '\(made)')", postgresql: ""),
                ]),
            ]))
            await setup.close()

            let storage = try makePlaintextSQLiteStorage(url)
            let declared = SchemaDeclaration(kitID: "legacy", version: 1, tables: [
                TableDeclaration(name: "legacy", columns: [.text("id"), .timestamp("made")], primaryKey: ["id"]),
            ])
            let before = try await storage.rowStore.query(
                table: "legacy", where: nil, orderBy: [], limit: nil, offset: nil)
            #expect(before.first?["made"] == .text(made))

            await #expect(throws: Rollback.self) {
                try await storage.transaction { _ in
                    try await application.apply(SchemaDeclaration(kitID: "unrelated", version: 1, tables: [
                        TableDeclaration(name: "unrelated", columns: [.text("id")], primaryKey: ["id"]),
                    ]), to: storage)
                    if let priorType {
                        try await application.apply(SchemaDeclaration(kitID: "legacy", version: 1, tables: [
                            TableDeclaration(name: "legacy", columns: [
                                .text("id"), ColumnDeclaration(name: "made", type: priorType),
                            ], primaryKey: ["id"]),
                        ]), to: storage)
                    }
                    if otherTask {
                        // A detached task does not inherit the transaction owner's
                        try await Task.detached { try await storage.openExisting(schema: declared) }.value
                    } else {
                        try await storage.openExisting(schema: declared)
                    }
                    throw Rollback()
                }
            }
            #expect(try await storage.tableExists("unrelated") == false)
            let after = try await storage.rowStore.query(
                table: "legacy", where: nil, orderBy: [], limit: nil, offset: nil)
            #expect(after.first?["made"] == .timestamp(expectedDate),
                    "registration must survive rollback even when its layout matches the transaction's write; prior type \(String(describing: priorType)), other task \(otherTask)")
            let projected = try await storage.rowStore.query(
                table: "legacy", where: nil, orderBy: [], limit: nil, offset: nil, columns: ["made"])
            #expect(projected.first?["made"] == .timestamp(expectedDate))
            await storage.close()
        }
    }
}
