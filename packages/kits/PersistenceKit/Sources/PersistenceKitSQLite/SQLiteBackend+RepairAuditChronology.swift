// SQLiteBackend+RepairAuditChronology.swift
//
// The audit chronology repair transaction on SQLiteBackend and its row and index probes.

import Foundation
import PersistenceKit

extension SQLiteBackend {
    func repairAuditChronology(now: Date) throws -> AuditChronologyRepairReport {
        try inOneStepTransaction {
            let columns = try auditRepairValidatedColumns()
            // A missing component means no row has a complete tuple, even when
            // surviving components are nonzero or the packed value is zero.
            // With all columns present, only NULL or all-zero sentinel tuples
            // need lossy recovery; intact full-width values must survive.
            let eligible = ["physical_time", "logical_count", "node_id"].allSatisfy { columns.contains($0) }
                ? """
                ("physical_time" IS NULL OR "logical_count" IS NULL OR "node_id" IS NULL
                 OR ("physical_time" = 0 AND "logical_count" = 0 AND "node_id" = 0 AND "hlc" != 0))
                """
                : "1"
            let additions = [
                ("reason", "TEXT"),
                ("physical_time", "INTEGER NOT NULL DEFAULT 0"),
                ("logical_count", "INTEGER NOT NULL DEFAULT 0"),
                ("node_id", "INTEGER NOT NULL DEFAULT 0"),
            ]
            for (name, declaration) in additions where !columns.contains(name) {
                // These identifiers and declarations are fixed, never stored input.
                try connection.exec("ALTER TABLE \"_storagekit_audit\" ADD COLUMN \"\(name)\" \(declaration)")
            }

            let count = try connection.prepare("SELECT COUNT(*) FROM \"_storagekit_audit\" NOT INDEXED WHERE \(eligible)")
            defer { count.finalize() }
            _ = try count.step()
            let rowsRepaired = count.columnInt64(0)
            // A cursor paused at SQLITE_ROW holds a read lock even on this
            // connection. Release it before DROP INDEX needs the schema lock.
            count.finalize()

            let rebuilt = try auditRepairChronologyIndexes()
            for name in ["_storagekit_audit_row_hlc", "_storagekit_audit_hlc"] {
                if try auditRepairHasRow("SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = '\(name)'") {
                    try connection.exec("DROP INDEX \"\(name)\"")
                }
            }
            if rowsRepaired > 0 {
                try connection.exec("""
                UPDATE "_storagekit_audit" NOT INDEXED
                SET \(SQLiteSchema.auditPackedHLCSetSQL)
                WHERE \(eligible)
                """)
            }
            // Do not create a ledger or issue an UPDATE on a healthy one. Both
            // unknown sentinels converge in this transaction to the same instant.
            if try auditRepairHasRow("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = '_storagekit_migrations'"),
               try auditRepairHasRow("""
                   SELECT 1 FROM "_storagekit_migrations" NOT INDEXED
                   WHERE typeof("applied_at") = 'integer'
                      OR (typeof("applied_at") = 'text' AND "applied_at" = '1970-01-01T00:00:00.000Z')
                   LIMIT 1
                   """) {
                try normalizeLegacyMigrationTimestamps(now: now, replacingIntegerZero: true)
            }
            return AuditChronologyRepairReport(rowsRepaired: rowsRepaired, rebuiltIndexes: rebuilt)
        }
    }

    func auditRepairHasRow(_ sql: String) throws -> Bool {
        let statement = try connection.prepare(sql)
        defer { statement.finalize() }
        return try statement.step()
    }

    func auditRepairIndexHasShape(_ name: String, columns: [String]) throws -> Bool {
        let list = try connection.prepare("PRAGMA index_list('_storagekit_audit')")
        defer { list.finalize() }
        var found = false
        while try list.step() {
            if list.columnText(1) == name {
                // index_list: unique (2), origin (3), partial (4). A partial or
                // unique index does not implement the shipped chronology index.
                guard list.columnInt64(2) == 0, list.columnText(3) == "c",
                      list.columnInt64(4) == 0 else { return false }
                found = true
            }
        }
        guard found else { return false }
        // Names here come only from the fixed index descriptors in auditRepairChronologyIndexes, never
        // from stored metadata or caller input interpolated as SQL identifiers.
        let info = try connection.prepare("PRAGMA index_xinfo('\(name)')")
        defer { info.finalize() }
        var actual: [String] = []
        while try info.step() {
            // xinfo's auxiliary rowid is not a key; expression keys (cid -2),
            // descending keys and non-BINARY collations are wrong coverage.
            if info.columnInt64(5) == 0 { continue }
            guard info.columnInt64(1) >= 0, info.columnInt64(3) == 0,
                  info.columnText(4) == "BINARY", let column = info.columnText(2) else { return false }
            actual.append(column)
        }
        return actual == columns
    }

    func auditRepairIndexEntriesMatch(_ name: String, columns: [String]) throws -> Bool {
        // rowid makes every projection distinct, including duplicate HLC/row
        // tuples. Both directions catch missing and surplus stored entries.
        // INDEXED BY plus full coverage forces reads from the actual btree;
        // NOT INDEXED reads the authoritative table even when entries are stale.
        let projection = (["rowid"] + columns.map { "\"\($0)\"" }).joined(separator: ", ")
        let indexed = "SELECT \(projection) FROM \"_storagekit_audit\" INDEXED BY \"\(name)\""
        let table = "SELECT \(projection) FROM \"_storagekit_audit\" NOT INDEXED"
        if try auditRepairHasRow("SELECT 1 FROM (\(indexed) EXCEPT \(table)) LIMIT 1") { return false }
        return try !auditRepairHasRow("SELECT 1 FROM (\(table) EXCEPT \(indexed)) LIMIT 1")
    }
}
