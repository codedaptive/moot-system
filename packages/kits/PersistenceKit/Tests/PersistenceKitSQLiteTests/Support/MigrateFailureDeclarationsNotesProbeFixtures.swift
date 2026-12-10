// MigrateFailureDeclarationsNotesProbeFixtures.swift
// MigrateFailureDeclarationsSQLiteTests setup: the notes seed and the notes registry probes.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    /// Inserts one `notes` row at `notesTable`'s layout and returns its key.
    func seedNote(_ storage: SQLiteStorage) async throws -> UUID {
        let id = UUID()
        _ = try await storage.rowStore.insert(table: "notes", values: [
            "id": .uuid(id), "body": .text("seed"),
        ])
        return id
    }

    /// The registry holds no entry for `notes`: a kit declaring another `notes` layout
    /// is accepted. An accepted probe runs CREATE TABLE IF NOT EXISTS and registers its
    /// own declaration, so when the table is absent it creates `notes` at the probe's
    /// layout. Call it as the last check of a state, or inside a transaction that rolls back.
    func expectNotesUnregistered(_ storage: SQLiteStorage) async {
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: Self.notesProbeKitID, version: 1, tables: [Self.otherNotesTable]))
        } catch {
            Issue.record("the registry must hold no notes entry, so a kit declaring another notes layout must be accepted; got \(error)")
        }
    }

    /// The registry holds `notes` owned by `owner` at `notesTable`'s layout. The probe
    /// declaring `notesTable` is accepted, and the probe declaring `otherNotesTable` is
    /// refused, naming `owner`. The physical table must already exist so the accepted
    /// probe does not create or recreate it. The probe still runs SQL and may write its
    /// schema version to the migration ledger.
    func expectNotesOwned(by owner: String, _ storage: SQLiteStorage) async {
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: Self.notesProbeKitID, version: 1, tables: [Self.notesTable]))
        } catch {
            Issue.record("the registry must hold notes at the owner's layout, so a kit declaring it must be accepted; got \(error)")
        }
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: Self.notesProbeKitID, version: 1, tables: [Self.otherNotesTable]))
            Issue.record("the registry must hold notes for \(owner), so a kit declaring another notes layout must be refused")
        } catch StorageError.constraintViolation(let detail) {
            #expect(detail.contains("from \(owner) and \(Self.notesProbeKitID)"),
                    "the refusal must name \(owner) as the owner (\(detail))")
        } catch {
            Issue.record("expected a constraintViolation from the notes probe, got \(error)")
        }
    }

    /// The state the owner's `notes` must keep after a replay that failed or was rolled
    /// back: the table is on disk at `notesTable`'s layout, the seeded row reads back
    /// typed, and the registry still holds the owner's declaration and owner.
    func expectNotesKept(_ storage: SQLiteStorage, seeded id: UUID, at url: URL) async throws {
        let tables = try rawNames(at: url, Self.tableList)
        #expect(tables.contains("notes"), "notes must be on disk (have \(tables))")
        let columns = try rawNames(at: url, Self.notesColumns)
        #expect(columns == ["id", "body"], "notes must keep its layout (have \(columns))")
        let rows = try await storage.rowStore.query(table: "notes")
        #expect(rows.count == 1, "the seeded notes row must survive (have \(rows.count))")
        #expect(rows.first?["id"] == .uuid(id), "notes.id must read back as a typed UUID")
        #expect(rows.first?["body"] == .text("seed"), "notes.body must read back as the seeded text")
        await expectNotesOwned(by: Self.notesOwnerID, storage)
    }
}
