// MigrateFailureDeclarationsTests+Drop.swift
// MigrateFailureDeclarationsSQLiteTests: D1 to D3 and R1, R1c, DROPs by another kit and by the owner (K-641, K-642).

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    // MARK: - D1 to D3: a DROP by another kit, a historical DROP, the owner's own DROP (K-641)

    /// D1 (K-641). MigrateOwner declares `records`. DropKit commits a hop that drops
    /// it, then a later hop fails. The committed DROP removes the table from disk,
    /// because applyOperation is not owner-checked. The registry must keep
    /// MigrateOwner's declaration and owner: DropKit's publish must not prune an
    /// entry it does not own.
    @Test func sqliteForeignCommittedDropKeepsOwnerDeclaration() async throws {
        let url = PersistenceScratchDirectory.url("foreign-drop-failing.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: Self.baseLayout())

        do {
            try await storage.migrate(to: Self.foreignDropFailingLayout())
            Issue.record("a hop whose statement fails must throw")
        } catch StorageError.migrationFailed(let version, _) {
            #expect(version == 3, "the failed hop is the 2 to 3 hop, so the error names version 3 (\(version))")
        } catch {
            Issue.record("expected migrationFailed from the failed foreign hop, got \(error)")
        }
        #expect(try await storage.currentSchemaVersion(for: Self.dropKitID) == 2,
                "DropKit's stored version must be its last committed hop, 2")
        let tables = try rawNames(at: url, Self.tableList)
        #expect(!tables.contains("records"), "the committed DropKit DROP must have dropped records from disk")
        // Recreate only the physical table, without registering a declaration,
        // so a typed read tests the owner's surviving registration directly.
        let id = UUID()
        do {
            var db: OpaquePointer?
            let opened = try SQLiteOpen.sqliteOpenV2(url.path, &db, SQLITE_OPEN_READWRITE, nil)
            defer { sqlite3_close(db) }
            guard opened == SQLITE_OK else {
                throw StorageError.backendError(underlying: "raw recreate open failed: \(opened)")
            }
            let sql = """
                CREATE TABLE records (id TEXT NOT NULL PRIMARY KEY, name TEXT NOT NULL);
                INSERT INTO records (id, name) VALUES ('\(id.uuidString)', 'seed');
                """
            let result = sqlite3_exec(db, sql, nil, nil, nil)
            guard result == SQLITE_OK else {
                throw StorageError.backendError(underlying: "raw recreate failed: \(result)")
            }
        }
        let rows = try await storage.rowStore.query(table: "records")
        #expect(rows.count == 1)
        #expect(rows.first?["id"] == .uuid(id), "records.id must still read back as a typed UUID")
        #expect(rows.first?["name"] == .text("seed"))
        await expectRecordsStillOwnedByOwner(storage)
        await storage.close()
    }

    /// D2 (K-641). DropKit's hop 1 to 2 (a DROP of `records`) was applied before
    /// MigrateOwner created the table, so it dropped nothing. The kit then reopens at
    /// version 2 with no pending hop, and the historical DROP must not prune
    /// MigrateOwner's declaration. The table stays on disk, typed, and owned by
    /// MigrateOwner.
    @Test func sqliteHistoricalForeignDropKeepsOwnerDeclaration() async throws {
        let url = PersistenceScratchDirectory.url("historical-foreign-drop.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: Self.historicalDropLayout())
        try await storage.open(schema: Self.baseLayout())
        let id = UUID()
        _ = try await storage.rowStore.insert(table: "records", values: [
            "id": .uuid(id), "name": .text("seed"),
        ])

        try await storage.open(schema: Self.historicalDropLayout())
        #expect(try await storage.currentSchemaVersion(for: Self.dropKitID) == 2,
                "DropKit's reopen must find its stored version at 2, with no hop pending")
        let rows = try await storage.rowStore.query(table: "records")
        #expect(rows.count == 1, "the historical DROP must leave the table's row in place")
        #expect(rows.first?["id"] == .uuid(id), "records.id must still read back as a typed UUID")
        #expect(rows.first?["name"] == .text("seed"), "records.name must still read back as typed text")
        await expectRegistryHoldsBaseLayout(storage)
        await storage.close()
    }

    /// D3 (K-641 control). MigrateOwner's own committed DropTable of `records` removes
    /// its declaration and owner, so ReclaimKit may then declare `records` at its own
    /// layout. The owner probe names ReclaimKit, which shows the prune reached the entry.
    @Test func sqliteOwnCommittedDropRemovesDeclarationAndOwner() async throws {
        let url = PersistenceScratchDirectory.url("own-committed-drop.sqlite")
        let storage = try makeStorage(url)
        try await storage.open(schema: SchemaDeclaration(
            kitID: Self.kitID, version: 1, tables: [Self.baseRecords, Self.sideTable]))
        try await storage.migrate(to: SchemaDeclaration(
            kitID: Self.kitID, version: 2, tables: [Self.sideTable],
            migrations: [Migration(fromVersion: 1, toVersion: 2, operations: [.dropTable(name: "records")])]))
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 2)

        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: Self.reclaimKitID, version: 1, tables: [Self.changedRecords]))
        } catch {
            Issue.record("the owner's own DropTable must remove its records declaration, so ReclaimKit must be accepted; got \(error)")
        }
        let columns = try rawNames(at: url, Self.recordsColumns)
        #expect(columns == ["id", "name", "ref_id"], "ReclaimKit's layout must be the one on disk (have \(columns))")
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: "MigrateProbe", version: 1, tables: [Self.baseRecords]))
            Issue.record("records must now be owned by ReclaimKit, so the base layout must be refused")
        } catch StorageError.constraintViolation(let detail) {
            #expect(detail.contains("from \(Self.reclaimKitID) and MigrateProbe"),
                    "the refusal must name \(Self.reclaimKitID) as the owner (\(detail))")
        } catch {
            Issue.record("expected a constraintViolation from the owner probe, got \(error)")
        }
        await storage.close()
    }

    // MARK: - R1 and R1c: the owner drops a table and declares it again (K-642)

    /// R1 (K-642). MigrateOwner's ladder drops `records` in hop 1 to 2 and declares it
    /// again at the changed layout in hop 2 to 3. After success the registry holds the
    /// re-declared layout under MigrateOwner, and a typed read decodes `ref_id`.
    @Test func sqliteRedeclaredTableIsRegisteredToOwner() async throws {
        let url = PersistenceScratchDirectory.url("redeclared-table.sqlite")
        let storage = try makeStorage(url)
        try await storage.migrate(to: Self.baseLayout())

        try await storage.migrate(to: Self.redeclaredLayout())
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 3)
        try await expectRedeclaredTypedRead(storage, at: url)
        await expectRedeclaredRegistry(storage)
        await storage.close()
    }

    /// R1c (K-642). The re-declaration of R1 followed by hop 3 to 4, which fails. The
    /// stored version stays at the last committed hop, 3, and the registry keeps the
    /// re-declared layout under MigrateOwner.
    @Test func sqliteRedeclaredTableKeptWhenLaterHopFails() async throws {
        let url = PersistenceScratchDirectory.url("redeclared-table-failing.sqlite")
        let storage = try makeStorage(url)
        try await storage.migrate(to: Self.baseLayout())

        do {
            try await storage.migrate(to: Self.redeclaredFailingLayout())
            Issue.record("the 3 to 4 hop must fail")
        } catch StorageError.migrationFailed(let version, _) {
            #expect(version == 4, "the failed hop is the 3 to 4 hop, so the error names version 4 (\(version))")
        } catch {
            Issue.record("expected migrationFailed from the 3 to 4 hop, got \(error)")
        }
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 3,
                "the stored version must be the last committed hop's, 3")
        try await expectRedeclaredTypedRead(storage, at: url)
        await expectRedeclaredRegistry(storage)
        await storage.close()
    }
}
