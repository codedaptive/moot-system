// SQLiteBackend+DropPackedAuditIndexes.swift
//
// Drops the audit indexes on the packed `hlc` column. Its field layout does
// not keep HLC order and no query reads those indexes, so an audit table
// carried over from an earlier schema loses them. Both open and migrate run
// this step, since migrate may run on a file that was never opened.

import PersistenceKit

extension SQLiteBackend {

    /// Drop `_storagekit_audit_row_hlc` and `_storagekit_audit_hlc` if they
    /// exist. Does nothing when neither is there, so it is safe to run more
    /// than once. Every SQLite error propagates.
    func dropPackedAuditIndexes() throws {
        for drop in SQLiteSchema.auditDropPackedIndexesSQL {
            try connection.exec(drop)
        }
    }
}
