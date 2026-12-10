// SQLiteBasicTests+Migrations.swift
// SQLiteBasicTests: the migration ledger, multi-kit schemas and the addColumn migration cases.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
@testable import PersistenceKitSQLite
import SQLCipher
import PersistenceKitTestSupport

extension SQLiteBasicTests {

    @Test func migrationLedgerWritesCanonicalTextAndNormalizesLegacyTimestamps() async throws {
        let tempDirectory = try PersistenceScratchDirectory.directory("migration-ledger")
        let dbURL = tempDirectory.appendingPathComponent("estate.sqlite")
        let configuration = EstateConfiguration(
            estateID: UUID(), backend: .sqlite(url: dbURL, busyTimeout: 5.0))
        let schema = makeSchema()

        let writer = try SQLiteStorage(configuration: configuration)
        try await writer.open(schema: schema)
        await writer.close()
        let written = try rawMigrationTimestamp(dbURL)
        #expect(written.storageClass == "text"
            && written.value.contains("T")
            && written.value.hasSuffix("Z")
            && written.value != "1970-01-01T00:00:00.000Z")

        try rawExec(dbURL, """
            DROP TABLE "_storagekit_migrations";
            CREATE TABLE "_storagekit_migrations" (
                "kit_id" TEXT NOT NULL,
                "version" INTEGER NOT NULL,
                "applied_at" INTEGER NOT NULL,
                PRIMARY KEY ("kit_id")
            );
            INSERT INTO "_storagekit_migrations" ("kit_id", "version", "applied_at")
            VALUES ('TestKit', 1, 1700000123456);
            """)
        let integerLegacy = try SQLiteStorage(configuration: configuration)
        #expect(try await integerLegacy.currentSchemaVersion(for: "TestKit") == 1)
        try await integerLegacy.open(schema: schema)
        await integerLegacy.close()
        let normalizedInteger = try rawMigrationTimestamp(dbURL)
        #expect(normalizedInteger.storageClass == "text"
            && normalizedInteger.value == "2023-11-14T22:15:23.456Z",
            "normalized integer timestamp: \(normalizedInteger.value)")

        try rawExec(dbURL, """
            UPDATE "_storagekit_migrations"
            SET "applied_at" = '1970-01-01T00:00:00.000Z'
            WHERE "kit_id" = 'TestKit'
            """)
        let sentinelLegacy = try SQLiteStorage(configuration: configuration)
        try await sentinelLegacy.open(schema: schema)
        await sentinelLegacy.close()
        let normalizedSentinel = try rawMigrationTimestamp(dbURL)
        #expect(normalizedSentinel.storageClass == "text"
            && normalizedSentinel.value != "1970-01-01T00:00:00.000Z")

        try rawExec(dbURL, """
            UPDATE "_storagekit_migrations"
            SET "applied_at" = '2024-02-03T04:05:06.789Z'
            WHERE "kit_id" = 'TestKit'
            """)
        let canonical = try SQLiteStorage(configuration: configuration)
        try await canonical.open(schema: schema)
        await canonical.close()
        #expect(try rawMigrationTimestamp(dbURL).value == "2024-02-03T04:05:06.789Z")
    }

    @Test func schemasFromMultipleKitsRetainTypedValues() async throws {
        let storage = try makeStorage()
        let applicationSchema = SchemaDeclaration(
            kitID: "ApplicationKit",
            version: 1,
            tables: [
                TableDeclaration(
                    name: "application_rows",
                    columns: [
                        .uuid("id"),
                        .timestamp("created_at"),
                        .bitmap("flags"),
                    ],
                    primaryKey: ["id"]
                )
            ]
        )
        let sideSchema = SchemaDeclaration(
            kitID: "SideKit",
            version: 1,
            tables: [
                TableDeclaration(
                    name: "_side_rows",
                    columns: [
                        .uuid("id"),
                        .timestamp("created_at"),
                        .bitmap("flags"),
                    ],
                    primaryKey: ["id"]
                )
            ]
        )

        try await storage.open(schema: applicationSchema)
        try await storage.migrate(to: sideSchema)

        let applicationID = UUID()
        let sideID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_750_000_000)
        _ = try await storage.rowStore.insert(
            table: "application_rows",
            values: [
                "id": .uuid(applicationID),
                "created_at": .timestamp(createdAt),
                "flags": .bitmap(0x05),
            ]
        )
        _ = try await storage.rowStore.insert(
            table: "_side_rows",
            values: [
                "id": .uuid(sideID),
                "created_at": .timestamp(createdAt),
                "flags": .bitmap(0x0A),
            ]
        )

        let applicationRows = try await storage.rowStore.query(
            table: "application_rows", where: nil
        )
        #expect(applicationRows.count == 1)
        #expect(applicationRows[0]["id"] == .uuid(applicationID))
        #expect(applicationRows[0]["created_at"] == .timestamp(createdAt))
        #expect(applicationRows[0]["flags"] == .bitmap(0x05))

        let transactionalSideRows = try await storage.transaction { transaction in
            try await transaction.rowStore.query(table: "_side_rows", where: nil)
        }
        #expect(transactionalSideRows.count == 1)
        #expect(transactionalSideRows[0]["id"] == .uuid(sideID))
        #expect(transactionalSideRows[0]["created_at"] == .timestamp(createdAt))
        #expect(transactionalSideRows[0]["flags"] == .bitmap(0x0A))
        await storage.close()
    }

    @Test func sameKitMigrationRefreshesTypedTableDeclaration() async throws {
        let storage = try makeStorage()
        let v1 = SchemaDeclaration(
            kitID: "TypedMigrationKit",
            version: 1,
            tables: [
                TableDeclaration(
                    name: "typed_rows",
                    columns: [.uuid("id")],
                    primaryKey: ["id"]
                )
            ]
        )
        let payloadColumn = ColumnDeclaration.uuid("payload_id", nullable: true)
        let v2 = SchemaDeclaration(
            kitID: "TypedMigrationKit",
            version: 2,
            tables: [
                TableDeclaration(
                    name: "typed_rows",
                    columns: [.uuid("id"), payloadColumn],
                    primaryKey: ["id"]
                )
            ],
            migrations: [
                Migration(
                    fromVersion: 1,
                    toVersion: 2,
                    operations: [.addColumn(table: "typed_rows", column: payloadColumn)]
                )
            ]
        )

        try await storage.open(schema: v1)
        try await storage.migrate(to: v2)
        let rowID = UUID()
        let payloadID = UUID()
        _ = try await storage.rowStore.insert(
            table: "typed_rows",
            values: ["id": .uuid(rowID), "payload_id": .uuid(payloadID)]
        )
        let rows = try await storage.rowStore.query(table: "typed_rows", where: nil)
        #expect(rows.count == 1)
        #expect(rows[0]["payload_id"] == .uuid(payloadID))
        await storage.close()
    }

    @Test func conflictingCrossKitTableDeclarationsFail() async throws {
        let storage = try makeStorage()
        let ownerSchema = SchemaDeclaration(
            kitID: "OwnerKit",
            version: 1,
            tables: [
                TableDeclaration(
                    name: "shared_rows",
                    columns: [.uuid("id")],
                    primaryKey: ["id"]
                )
            ]
        )
        let conflictingSchema = SchemaDeclaration(
            kitID: "ConflictingKit",
            version: 1,
            tables: [
                TableDeclaration(
                    name: "shared_rows",
                    columns: [.text("id")],
                    primaryKey: ["id"]
                )
            ]
        )
        try await storage.open(schema: ownerSchema)

        do {
            try await storage.migrate(to: conflictingSchema)
            Issue.record("expected conflicting cross-kit declaration to fail")
        } catch let StorageError.constraintViolation(detail) {
            #expect(detail.contains("shared_rows"))
            #expect(detail.contains("OwnerKit"))
            #expect(detail.contains("ConflictingKit"))
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        await storage.close()
    }

    /// Opening a FRESH database directly at a schema whose latest table already
    /// declares the added column must not fail. The open path creates every
    /// table at the latest schema first, then replays migrations from version 0
    /// — so the v1→v2 addColumn targets a column that already exists. The
    /// emitter must treat addColumn idempotently (ADD COLUMN IF NOT EXISTS
    /// semantics), mirroring CREATE TABLE IF NOT EXISTS, so a fresh database does
    /// not fail with "duplicate column name".
    @Test func freshOpenWithAddColumnMigrationIsIdempotent() async throws {
        let storage = try makeStorage()
        let schemaV2 = SchemaDeclaration(
            kitID: "TestKit",
            version: 2,
            tables: [
                TableDeclaration(
                    name: "drawers",
                    columns: [
                        .uuid("row_id"),
                        .bitmap("adjective"),
                        .bitmap("operational"),
                        .bitmap("provenance"),
                        .text("verbatim"),
                        .timestamp("captured_at"),
                        // Latest schema already carries the column the migration adds.
                        .text("notes", nullable: true)
                    ],
                    primaryKey: ["row_id"]
                )
            ],
            migrations: [
                Migration(
                    fromVersion: 1,
                    toVersion: 2,
                    operations: [
                        .addColumn(table: "drawers", column: .text("notes", nullable: true))
                    ]
                )
            ]
        )
        // Direct open on a brand-new file — the addColumn migration replays
        // against a table that already has `notes`. Must succeed, not throw.
        try await storage.open(schema: schemaV2)
        let version = try await storage.currentSchemaVersion()
        #expect(version == 2)
        await storage.close()
    }
}
