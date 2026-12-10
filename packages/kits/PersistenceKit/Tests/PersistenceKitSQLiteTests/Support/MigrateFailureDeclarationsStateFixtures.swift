// MigrateFailureDeclarationsStateFixtures.swift
// MigrateFailureDeclarationsSQLiteTests setup: the records seed and the after-failure state checks.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import PersistenceKitTestSupport
import SQLCipher
import Testing

extension MigrateFailureDeclarationsSQLiteTests {

    /// Inserts one `records` row at the base layout and returns its key, so the
    /// hops run against a row, as they do on the other backends.
    func seedRecord(_ storage: SQLiteStorage) async throws -> UUID {
        let id = UUID()
        _ = try await storage.rowStore.insert(table: "records", values: [
            "id": .uuid(id), "name": .text("seed"),
        ])
        return id
    }

    /// The state after a failed first hop (S-88, S-59): `side_table` cannot be
    /// written, the stored version is 1, and the registry holds the base layout.
    func expectFirstHopFailureKeptDeclarations(_ storage: SQLiteStorage) async throws {
        await expectSideTableRefused(storage)
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 1,
                "the stored version must stay at 1 after the failed first hop")
        await expectRegistryHoldsBaseLayout(storage)
    }

    /// The state after a later hop failed (S-89): the stored version is the last
    /// committed hop's, `linked` and the seeded `records` row take typed UUIDs, the
    /// failed hop's `score` and `tag` are absent, and the registry holds the
    /// committed layouts.
    func expectCommittedHopKept(_ storage: SQLiteStorage, seeded id: UUID) async throws {
        #expect(try await storage.currentSchemaVersion(for: Self.kitID) == 2,
                "the stored version must be the last committed hop's, 2")

        let linkedID = UUID()
        _ = try await storage.rowStore.insert(table: "linked", values: [
            "id": .uuid(linkedID), "ref_id": .uuid(Self.refID),
        ])
        let linked = try await storage.rowStore.query(
            table: "linked", where: .eq(Column(table: "linked", name: "id"), .uuid(linkedID)))
        #expect(linked.first?["ref_id"] == .uuid(Self.refID),
                "linked.ref_id must read back as a typed UUID")

        let key = Column(table: "records", name: "id")
        let updated = try await storage.rowStore.update(
            table: "records", values: ["ref_id": .uuid(Self.refID)], where: .eq(key, .uuid(id)))
        #expect(updated == 1, "the seeded records row must take the committed ref_id")
        let record = try await storage.rowStore.query(table: "records", where: .eq(key, .uuid(id)))
        #expect(record.first?["ref_id"] == .uuid(Self.refID),
                "records.ref_id must read back as a typed UUID")
        #expect(record.first?["score"] == nil, "the failed hop's score must not survive")
        #expect(record.first?["tag"] == nil, "the failed hop's tag must not survive")

        await expectCommittedRegistry(storage)
    }

    /// The owner of `records` after another kit's committed DROP (D1). A kit that
    /// declares the changed layout is refused, and the refusal names MigrateOwner. A
    /// registry that dropped the entry accepts that declaration and fails here.
    /// The probe must be refused before any declaration or physical DDL is published.
    func expectRecordsStillOwnedByOwner(_ storage: SQLiteStorage) async {
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: "MigrateProbe", version: 1, tables: [Self.changedRecords]))
            Issue.record("the registry must still hold MigrateOwner's records declaration, so a kit declaring another layout must be refused")
        } catch StorageError.constraintViolation(let detail) {
            #expect(detail.contains("from \(Self.kitID) and MigrateProbe"),
                    "the refusal must name \(Self.kitID) as the owner (\(detail))")
        } catch {
            Issue.record("expected a constraintViolation from the owner probe, got \(error)")
        }
    }

    /// The registry after MigrateOwner re-declared `records` (R1, R1c). A kit declaring
    /// the re-declared layout is accepted. A kit declaring the base layout is refused,
    /// and the refusal names MigrateOwner: the entry is MigrateOwner's, at the new layout.
    func expectRedeclaredRegistry(_ storage: SQLiteStorage) async {
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: "MigrateProbe", version: 1, tables: [Self.changedRecords]))
        } catch {
            Issue.record("the registry must hold the re-declared records layout, so a kit declaring it must be accepted; got \(error)")
        }
        do {
            try await storage.migrate(to: SchemaDeclaration(
                kitID: "MigrateProbe", version: 1, tables: [Self.baseRecords]))
            Issue.record("the registry must not hold the base records layout after the re-declaration, so a kit declaring it must be refused")
        } catch StorageError.constraintViolation(let detail) {
            #expect(detail.contains("from \(Self.kitID) and MigrateProbe"),
                    "the refusal must name \(Self.kitID) as the owner (\(detail))")
        } catch {
            Issue.record("expected a constraintViolation from the base-layout probe, got \(error)")
        }
    }

    /// A `records` row at the re-declared layout round-trips with a typed UUID
    /// `ref_id`, and the table on disk has that layout.
    func expectRedeclaredTypedRead(_ storage: SQLiteStorage, at url: URL) async throws {
        let columns = try rawNames(at: url, Self.recordsColumns)
        #expect(columns == ["id", "name", "ref_id"],
                "records must be on disk at the re-declared layout (have \(columns))")
        let id = UUID()
        _ = try await storage.rowStore.insert(table: "records", values: [
            "id": .uuid(id), "name": .text("n"), "ref_id": .uuid(Self.refID),
        ])
        let key = Column(table: "records", name: "id")
        let rows = try await storage.rowStore.query(table: "records", where: .eq(key, .uuid(id)))
        #expect(rows.first?["ref_id"] == .uuid(Self.refID),
                "records.ref_id must read back as a typed UUID after the re-declaration")
    }
}
