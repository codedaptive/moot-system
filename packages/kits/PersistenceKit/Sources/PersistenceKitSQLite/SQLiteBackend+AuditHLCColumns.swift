// SQLiteBackend+AuditHLCColumns.swift
//
// Gives an audit table created before the full-precision HLC columns joined
// the audit DDL those three columns, and fills them from the packed value.
// CREATE TABLE IF NOT EXISTS never adds a column to a table that is already
// there, so this runs on open and on migrate, since migrate may run on a file
// that was never opened.

import PersistenceKit

extension SQLiteBackend {

    /// Add `physical_time`, `logical_count` and `node_id` to
    /// `_storagekit_audit` where missing, then backfill them from `hlc`. Does
    /// nothing when `main` holds no such base table. Safe to run more than
    /// once: an existing column is left alone and the backfill skips rows whose
    /// `physical_time` is already non-zero.
    func addAuditHLCColumnsAndBackfill() throws {
        guard try mainHasBaseTable("_storagekit_audit") else { return }
        // Upgrade migration (HLC_PACKED_ORDER_UNSOUND): estates created before
        // the full-precision HLC columns joined the audit DDL need ALTER TABLE
        // (ignoring every error, as a column that already exists is the expected one), then a
        // backfill from the packed value so the chronological ORDER BY —
        // (physical_time, logical_count, node_id) — covers pre-migration rows.
        var addedHLCColumns = false
        for column in ["\"physical_time\"", "\"logical_count\"", "\"node_id\""] {
            do {
                try connection.exec("""
                    ALTER TABLE "_storagekit_audit" ADD COLUMN \(column) INTEGER NOT NULL DEFAULT 0
                """)
                addedHLCColumns = true
            } catch {
                // "duplicate column name" on estates that already have it — expected.
            }
        }
        if addedHLCColumns {
            // An index installed while these names resolved as DQS literals holds
            // literal entries, not the added columns' defaults. The backfill's
            // WHERE could use that index and miss every row. Drop both chrono
            // indices here, only when extending the audit layout;
            // `createAuditChronoIndexes` rebuilds them after the backfill.
            try connection.exec("""
                DROP INDEX IF EXISTS "_storagekit_audit_row_chrono";
                DROP INDEX IF EXISTS "_storagekit_audit_chrono";
            """)
        }
        try connection.exec(SQLiteSchema.auditBackfillFullHLCSQL)
    }
}
