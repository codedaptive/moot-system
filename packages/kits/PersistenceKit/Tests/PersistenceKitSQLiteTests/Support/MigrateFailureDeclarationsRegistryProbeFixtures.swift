// MigrateFailureDeclarationsRegistryProbeFixtures.swift
// MigrateFailureDeclarationsSQLiteTests setup: the records registry probes and the side_table check.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    /// Reads the registered `records` layout through the migrate path that checks
    /// it, in both directions. A kit other than the owner that declares the base
    /// layout is accepted only while the registry holds the base layout. A kit
    /// that declares the changed layout is refused, and the refusal names the
    /// owner, only while the registry holds the base layout. Each probe fails when
    /// the registry holds the other layout. Neither probe alters the table: the
    /// accepted one runs CREATE TABLE IF NOT EXISTS over a table that exists, and
    /// the refused one stops before any DDL.
    func expectRegistryHoldsBaseLayout(_ storage: SQLiteStorage) async {
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: "MigrateProbe", version: 1, tables: [Self.baseRecords]))
        } catch {
            Issue.record("the registry must hold the base records layout, so a kit declaring it must be accepted; got \(error)")
        }
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: "MigrateProbe", version: 1, tables: [Self.changedRecords]))
            Issue.record("the registry must not hold the changed records layout, so a kit declaring it must be refused")
        } catch StorageError.constraintViolation(let detail) {
            #expect(detail.contains("from \(Self.kitID) and MigrateProbe"),
                    "the refusal must name \(Self.kitID) as the owner (\(detail))")
        } catch {
            Issue.record("expected a constraintViolation from the changed-layout probe, got \(error)")
        }
    }

    /// The registry after a later hop committed and the next one failed (S-89).
    /// Three probes, each failing when the registry holds another layout:
    /// `records` at the layout the committed hop wrote is accepted; the base layout
    /// is refused, naming the owner; and `linked` at a layout other than the
    /// owner's is refused, naming the owner, which proves `linked` is registered.
    func expectCommittedRegistry(_ storage: SQLiteStorage) async {
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: "MigrateProbe", version: 1, tables: [Self.changedRecords]))
        } catch {
            Issue.record("the registry must hold the records layout the committed hop wrote, so a kit declaring it must be accepted; got \(error)")
        }
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: "MigrateProbe", version: 1, tables: [Self.baseRecords]))
            Issue.record("the registry must not hold the base records layout once the committed hop wrote ref_id, so a kit declaring it must be refused")
        } catch StorageError.constraintViolation(let detail) {
            #expect(detail.contains("from \(Self.kitID) and MigrateProbe"),
                    "the refusal must name \(Self.kitID) as the owner (\(detail))")
        } catch {
            Issue.record("expected a constraintViolation from the base-layout probe, got \(error)")
        }
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: "MigrateProbe", version: 1, tables: [Self.otherLinked]))
            Issue.record("the registry must hold linked, so a kit declaring a different linked layout must be refused")
        } catch StorageError.constraintViolation(let detail) {
            #expect(detail.contains("from \(Self.kitID) and MigrateProbe"),
                    "the refusal must name \(Self.kitID) as the owner (\(detail))")
        } catch {
            Issue.record("expected a constraintViolation from the linked probe, got \(error)")
        }
    }

    /// An insert into `side_table` is refused after a failed first hop: the table
    /// the migrate declared for the first time must not exist.
    func expectSideTableRefused(_ storage: SQLiteStorage) async {
        await #expect(throws: (any Error).self,
                      "side_table must not exist after the failed first hop, so an insert into it must throw") {
            _ = try await storage.rowStore.insert(table: "side_table", values: [
                "id": .uuid(UUID()), "note": .text("n"),
            ])
        }
    }
}
