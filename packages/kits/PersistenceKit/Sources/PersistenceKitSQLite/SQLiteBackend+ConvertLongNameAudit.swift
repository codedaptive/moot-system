// SQLiteBackend+ConvertLongNameAudit.swift
//
// Converts an audit table in the long-name layout to the short names the audit
// DDL and every audit read and write use. Shipped Rust builds wrote the
// long-name layout, and the two ports share one file format, so a file created
// by one must open in the other. Renaming the columns in place keeps every row,
// the primary key and the indices.

import PersistenceKit

extension SQLiteBackend {

    /// Long column name to short column name, for the columns every long-name
    /// layout has.
    private static let longNameAuditRenames: [(String, String)] = [
        ("before_adjective", "before_adj"),
        ("before_operational", "before_op"),
        ("before_provenance", "before_pv"),
        ("after_adjective", "after_adj"),
        ("after_operational", "after_op"),
        ("after_provenance", "after_pv"),
        ("before_lattice_anchor", "before_udc"),
        ("after_lattice_anchor", "after_udc"),
    ]

    /// Rename a long-name `_storagekit_audit` to the short names, in one
    /// transaction. Does nothing when `main` has no such base table or the
    /// table has no `before_adjective` column (already short, or not an audit
    /// layout this knows). The QID columns are optional in the long layout:
    /// each is renamed when present and added when absent, so the result always
    /// has `before_qid` and `after_qid`. Any failure rolls the whole step back,
    /// leaving the table as it was, and throws.
    func convertLongNameAuditTable() throws {
        let table = "_storagekit_audit"
        guard try mainHasBaseTable(table), try columnExists(table: table, column: "before_adjective") else {
            return
        }
        let quotedTable = SQLQuoting.identifier(table)
        try inOneStepTransaction {
            for (long, short) in Self.longNameAuditRenames {
                try renameColumn(quotedTable, from: long, to: short)
            }
            if try columnExists(table: table, column: "before_lattice_qid") {
                try renameColumn(quotedTable, from: "before_lattice_qid", to: "before_qid")
            } else {
                try connection.exec("ALTER TABLE \(quotedTable) ADD COLUMN \"before_qid\" INTEGER")
            }
            if try columnExists(table: table, column: "after_lattice_qid") {
                try renameColumn(quotedTable, from: "after_lattice_qid", to: "after_qid")
            } else {
                // SQLite adds a NOT NULL column only with a default; 0 is the
                // QID pointer a row without one reads as.
                try connection.exec(
                    "ALTER TABLE \(quotedTable) ADD COLUMN \"after_qid\" INTEGER NOT NULL DEFAULT 0")
            }
        }
    }

    private func renameColumn(_ quotedTable: String, from long: String, to short: String) throws {
        try connection.exec(
            "ALTER TABLE \(quotedTable) RENAME COLUMN \(SQLQuoting.identifier(long)) TO \(SQLQuoting.identifier(short))")
    }
}
