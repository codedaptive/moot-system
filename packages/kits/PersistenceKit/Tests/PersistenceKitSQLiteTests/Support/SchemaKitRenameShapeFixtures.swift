// SchemaKitRenameShapeFixtures.swift
// SchemaKitRenameTests setup: the drawer seeds and the read-shape and ownership checks.

import Foundation
import PersistenceKit
import PersistenceKitSQLite
import Testing
import PersistenceKitTestSupport

extension SchemaKitRenameTests {

    /// Writes one `drawers` row that carries `refID` in `ref_id`.
    func seedDrawer(_ storage: SQLiteStorage, refID: UUID) async throws {
        _ = try await storage.rowStore.insert(table: "drawers", values: [
            "id": .uuid(UUID()), "name": .text("drawer"), "ref_id": .uuid(refID),
        ])
    }

    /// Requires `drawers` to show `ref_id` as a uuid on both read paths: the
    /// typed row read and the inventory snapshot. Each decodes through the
    /// table's registration, so each passes only when the registration
    /// describes the migrated table.
    func expectRefIDShape(_ storage: SQLiteStorage, refID: UUID) async throws {
        let rows = try await storage.rowStore.query(table: "drawers", where: nil)
        let row = try #require(rows.first)
        #expect(Set(row.values.keys) == Set(["id", "name", "ref_id"]),
                "the typed read must return the migrated column set")
        #expect(row["ref_id"] == .uuid(refID), "the typed read must decode ref_id as a uuid")

        let snapshot = try await storage.captureInventorySnapshot()
        let drawer = try #require(snapshot.drawers.first)
        #expect(Set(drawer.values.keys) == Set(["id", "name", "ref_id"]),
                "the inventory snapshot must carry the migrated column set")
        #expect(drawer["ref_id"] == .uuid(refID),
                "the inventory snapshot must decode ref_id as a uuid")
    }

    /// Requires `migrate(to:)` under `kitID` with the changed `drawers` layout
    /// to be refused as a conflicting declaration. `kitID` does not own
    /// `drawers`, and the refusal happens before any DDL or ledger write.
    func expectNotOwner(_ storage: SQLiteStorage, kitID: String, version: Int) async {
        do {
            try await storage.migrate(to: Self.changedLayout(kitID: kitID, version: version))
            Issue.record("\(kitID) must not own drawers, so its differing layout must be refused")
        } catch StorageError.constraintViolation(let detail) {
            #expect(detail.contains("conflicting declarations"),
                    "the refusal must name the conflicting declarations (\(detail))")
            #expect(detail.contains("drawers"), "the refusal must name drawers (\(detail))")
        } catch {
            Issue.record("expected a constraintViolation for \(kitID), got \(error)")
        }
    }

    /// Writes one `drawers` row in the base layout: `id` and `name`, no `ref_id`.
    func seedBaseDrawer(_ storage: SQLiteStorage) async throws {
        _ = try await storage.rowStore.insert(table: "drawers", values: [
            "id": .uuid(UUID()), "name": .text("base drawer"),
        ])
    }

    /// Requires `drawers` to show the base column set on both read paths, the
    /// counterpart of `expectRefIDShape`. The snapshot's preflight names every
    /// column the table's declaration lists, so a declaration that still lists
    /// `ref_id` fails on a table without that column. That failure is recorded
    /// as an issue about the rolled-back layout.
    func expectBaseShape(_ storage: SQLiteStorage) async throws {
        let rows = try await storage.rowStore.query(table: "drawers", where: nil)
        let row = try #require(rows.first)
        #expect(Set(row.values.keys) == Set(["id", "name"]),
                "the typed read must return the base column set")

        let snapshot: InventorySnapshot
        do {
            snapshot = try await storage.captureInventorySnapshot()
        } catch {
            Issue.record("the inventory snapshot must read the rolled-back layout, but it threw \(error)")
            return
        }
        let drawer = try #require(snapshot.drawers.first)
        #expect(Set(drawer.values.keys) == Set(["id", "name"]),
                "the inventory snapshot must carry the base column set")
    }
}
