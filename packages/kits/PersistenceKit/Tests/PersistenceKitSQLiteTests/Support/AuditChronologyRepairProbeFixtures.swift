// AuditChronologyRepairProbeFixtures.swift
// AuditChronologyRepairTests setup: reads and probes.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitTestSupport
import PersistenceKitSQLiteConfig
@testable import PersistenceKitSQLite
import SQLCipher

extension AuditChronologyRepairTests {

    // MARK: - Reads and probes

    /// The first integer of the first row `sql` returns, or 0 when it returns none.
    static func scalarValue(_ connection: SQLiteConnection, _ sql: String) throws -> Int64 {
        let stmt = try connection.prepare(sql)
        defer { stmt.finalize() }
        guard try stmt.step() else { return 0 }
        return stmt.columnInt64(0)
    }

    /// The text of one column of every row `sql` returns.
    static func textRows(_ connection: SQLiteConnection, _ sql: String, column: Int32 = 0) throws -> [String] {
        let stmt = try connection.prepare(sql)
        defer { stmt.finalize() }
        var rows: [String] = []
        while try stmt.step() {
            rows.append(stmt.columnText(column) ?? "")
        }
        return rows
    }

    /// The stored physical_time, logical_count and node_id of one row, read from the table.
    static func splitValues(_ connection: SQLiteConnection, _ row: UUID) throws -> [Int64] {
        let stmt = try connection.prepare(
            "SELECT physical_time, logical_count, node_id FROM \"_storagekit_audit\" WHERE row_id = '\(row.uuidString)'")
        defer { stmt.finalize() }
        guard try stmt.step() else { return [] }
        return [stmt.columnInt64(0), stmt.columnInt64(1), stmt.columnInt64(2)]
    }

    /// The SQLite `quote()` of the packed `hlc` stored for one row, read from the table. quote()
    /// shows the storage class: TEXT in single quotes, BLOB as X'..', REAL in decimal form.
    static func storedHLCQuote(_ connection: SQLiteConnection, _ row: UUID) throws -> String {
        try textRows(connection, "SELECT quote(\"hlc\") FROM \"_storagekit_audit\" NOT INDEXED WHERE \"row_id\" = '\(row.uuidString)'").first ?? ""
    }

    /// The number of rows of `row` in the table that satisfy `predicate`. NOT INDEXED reads
    /// the table itself, so the count does not depend on what the stored chronological
    /// entries say.
    static func tableRowCount(_ connection: SQLiteConnection, _ row: UUID, matching predicate: String) throws -> Int64 {
        try scalarValue(connection, "SELECT COUNT(*) FROM \"_storagekit_audit\" NOT INDEXED WHERE \"row_id\" = '\(row.uuidString)' AND \(predicate)")
    }

    /// The result of `PRAGMA integrity_check`, joined into one string. A healthy database gives "ok".
    static func integrityResult(_ connection: SQLiteConnection) throws -> String {
        try textRows(connection, "PRAGMA integrity_check").joined(separator: "\n")
    }

    /// The index-only projection the detector compares, which includes rowid, and the table
    /// projection of the same columns. The row index also carries row_id.
    static func indexProjection(_ index: String) -> String {
        index == chronoIndexName
            ? "rowid, physical_time, logical_count, node_id"
            : "rowid, row_id, physical_time, logical_count, node_id"
    }

    /// The projection read through the index, with INDEXED BY, so its values come from the
    /// index's stored entries.
    static func indexedSelect(_ index: String) -> String {
        "SELECT \(indexProjection(index)) FROM \"_storagekit_audit\" INDEXED BY \"\(index)\""
    }

    /// Entries of `index` that disagree with the table, counted in both directions of
    /// EXCEPT. The index projection is read through the index, and the table projection
    /// with NOT INDEXED, so its values come from the table. Zero means the entries agree.
    /// EXCEPT treats two NULLs as equal, so a NULL that both sides hold is a match.
    static func mismatchCount(_ connection: SQLiteConnection, index: String) throws -> Int64 {
        let indexed = indexedSelect(index)
        let table = "SELECT \(indexProjection(index)) FROM \"_storagekit_audit\" NOT INDEXED"
        let forward = try scalarValue(connection, "SELECT COUNT(*) FROM (\(indexed) EXCEPT \(table))")
        let backward = try scalarValue(connection, "SELECT COUNT(*) FROM (\(table) EXCEPT \(indexed))")
        return forward + backward
    }

    /// The EXPLAIN QUERY PLAN detail lines for `select`.
    static func planDetails(_ connection: SQLiteConnection, _ select: String) throws -> [String] {
        try textRows(connection, "EXPLAIN QUERY PLAN \(select)", column: 3)
    }

    /// True when the plan for the index-only projection of `index` reads the index alone.
    static func usesCoveringIndex(_ connection: SQLiteConnection, _ index: String) throws -> Bool {
        let plan = try planDetails(connection, indexedSelect(index))
        return plan.contains { $0.contains("COVERING INDEX \(index)") }
    }

    /// The write probe for one call. The repair connection gives row DML through
    /// total_changes. A second connection gives commits (data_version) and schema
    /// changes (schema_version), which total_changes does not count.
    static func writeProbe(_ storage: SQLiteStorage, observer: SQLiteConnection) async throws -> WriteProbe {
        let connection = await storage.backend.connection
        let handle = try #require(connection.handle, "the repair connection has no handle")
        let dataVersion = try scalarValue(observer, "PRAGMA data_version")
        let schemaVersion = try scalarValue(observer, "PRAGMA schema_version")
        return WriteProbe(
            totalChanges: Int64(sqlite3_total_changes(handle)),
            dataVersion: dataVersion,
            schemaVersion: schemaVersion)
    }

    /// The error the repair throws at `now`, or nil when the call returns.
    static func repairFailure(_ storage: SQLiteStorage, now: Date) async -> (any Error)? {
        do {
            _ = try await storage.repairAuditChronology(now: now)
            return nil
        } catch {
            return error
        }
    }

    /// An audit event for the healthy estate, written through the shipped append path.
    static func auditEvent(row: UUID, hlc: HLC) -> AuditEvent {
        AuditEvent(
            estateUuid: UUID(),
            rowId: row,
            hlc: hlc,
            verb: "insert",
            beforeBitmaps: nil,
            afterBitmaps: (1, 2, 3),
            beforeLatticeAnchor: nil,
            afterLatticeAnchor: LatticeAnchor(udcCode: 0),
            actor: "tester"
        )
    }
}
