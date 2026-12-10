// SQLiteSchema+InternalTables.swift
//
// DDL for the PersistenceKit-internal tables and their audit indexes.

import Foundation

extension SQLiteSchema {

    // MARK: - PersistenceKit-internal tables

    static let migrationsTableSQL = """
    CREATE TABLE IF NOT EXISTS "_storagekit_migrations" (
      "kit_id" TEXT NOT NULL,
      "version" INTEGER NOT NULL,
      "applied_at" TEXT NOT NULL,
      PRIMARY KEY ("kit_id")
    )
    """

    /// Internal audit log table (single source of truth for audit
    /// events). Schema:
    ///   event_id TEXT PK
    ///   hlc INTEGER PK
    ///   estate_uuid TEXT
    ///   row_id TEXT (indexed)
    ///   verb TEXT
    ///   before_adj INTEGER NULL
    ///   before_op  INTEGER NULL
    ///   before_pv  INTEGER NULL
    ///   after_adj  INTEGER
    ///   after_op   INTEGER
    ///   after_pv   INTEGER
    ///   before_udc INTEGER NULL
    ///   before_qid INTEGER NULL
    ///   after_udc  INTEGER
    ///   after_qid  INTEGER
    ///   actor      TEXT
    ///   reason     TEXT NULL   — caller-supplied reason for the mutation;
    ///                            NULL when no reason was provided
    static let auditTableSQL = """
    CREATE TABLE IF NOT EXISTS "_storagekit_audit" (
      "event_id" TEXT NOT NULL,
      "hlc" INTEGER NOT NULL,
      "estate_uuid" TEXT NOT NULL,
      "row_id" TEXT NOT NULL,
      "verb" TEXT NOT NULL,
      "before_adj" INTEGER,
      "before_op" INTEGER,
      "before_pv" INTEGER,
      "after_adj" INTEGER NOT NULL,
      "after_op" INTEGER NOT NULL,
      "after_pv" INTEGER NOT NULL,
      "before_udc" INTEGER,
      "before_qid" INTEGER,
      "after_udc" INTEGER NOT NULL,
      "after_qid" INTEGER NOT NULL,
      "actor" TEXT NOT NULL,
      "reason" TEXT,
      "physical_time" INTEGER NOT NULL DEFAULT 0,
      "logical_count" INTEGER NOT NULL DEFAULT 0,
      "node_id" INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY ("event_id", "hlc")
    )
    """

    // Audit ordering indexes are on the full-precision HLC columns
    // (physical_time, logical_count, node_id) — the chronological key every
    // audit read orders by. The packed `hlc` column is NOT an ordering key:
    // its field layout (node in the top byte, logical above physical) does
    // not preserve HLC order, so the packed column is kept only as the PK dedup
    // component. Packed-column indexes from earlier schemas are dropped at open
    // and migrate (no query uses them).
    static let auditIndexSQL = """
    CREATE INDEX IF NOT EXISTS "_storagekit_audit_row_chrono" ON "_storagekit_audit" ("row_id", "physical_time", "logical_count", "node_id")
    """

    static let auditHLCIndexSQL = """
    CREATE INDEX IF NOT EXISTS "_storagekit_audit_chrono" ON "_storagekit_audit" ("physical_time", "logical_count", "node_id")
    """

    static let auditDropPackedIndexesSQL = [
        "DROP INDEX IF EXISTS \"_storagekit_audit_row_hlc\"",
        "DROP INDEX IF EXISTS \"_storagekit_audit_hlc\"",
    ]

    /// One-time backfill for estates whose audit rows predate the
    /// full-precision HLC columns: reconstruct the three columns from the
    /// packed value so the chronological ORDER BY covers old rows. The
    /// packed form truncates physicalTime to 40 bits and nodeID to its low
    /// byte, so backfilled values carry exactly what `HLC(packed:)` would
    /// recover — the best available for pre-migration rows. Idempotent: a
    /// row whose columns are already populated fails the WHERE guard, and
    /// re-deriving a legitimately-zero physical_time row from its packed
    /// value writes back identical values. SQLite `>>` sign-extends
    /// negative integers; the `& 0xFFFF` / `& 0xFF` masks make the shifts
    /// layout-exact regardless of sign.
    static let auditBackfillFullHLCSQL = """
    UPDATE "_storagekit_audit"
    SET \(auditPackedHLCSetSQL)
    WHERE "physical_time" = 0 AND "hlc" != 0
    """

    /// Shared packed extraction for ordinary open and explicit chronology repair.
    /// Keep the packed format's 40-bit physical, 16-bit logical and signed-byte
    /// node recovery identical at both call sites; intact full-width tuples must
    /// never pass through this lossy recovery expression during explicit repair.
    static let auditPackedHLCSetSQL = """
    "physical_time" = ("hlc" & 0xFFFFFFFFFF),
        "logical_count" = (("hlc" >> 40) & 0xFFFF),
        "node_id" = CASE WHEN (("hlc" >> 56) & 0xFF) >= 128
                         THEN (("hlc" >> 56) & 0xFF) - 256
                         ELSE (("hlc" >> 56) & 0xFF) END
    """

    /// Blob storage table.
    static let blobTableSQL = """
    CREATE TABLE IF NOT EXISTS "_storagekit_blobs" (
      "key" TEXT PRIMARY KEY NOT NULL,
      "bytes" BLOB NOT NULL
    )
    """
}
