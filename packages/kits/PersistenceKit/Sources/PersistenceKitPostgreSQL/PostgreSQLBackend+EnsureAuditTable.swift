// PostgreSQLBackend+EnsureAuditTable.swift
//
// The `_storagekit_audit` DDL, run by `applySchema` on every open and by the
// audit log's append, iterate and count.

import PersistenceKit
@preconcurrency import PostgresNIO
import Logging

extension PostgreSQLBackend {
    /// Create `_storagekit_audit` in the PostgreSQL audit layout both ports
    /// share (ruling R-35, PERSISTENCEKIT_SPEC B-10): ids as uppercase UUID
    /// TEXT, the packed `hlc` as the primary-key dedup component next to the
    /// full-precision `physical_time` / `logical_count` / `node_id`, and the
    /// two chronological indexes every read orders by. The DDL matches the other port's
    /// `AUDIT_TABLE`, `AUDIT_INDEX` and `AUDIT_CHRONO_INDEX`, so a database
    /// either port made opens in the other. Every statement is idempotent.
    ///
    /// `applySchema` runs it on every open, before the ladder (SPEC I-7, "Before
    /// the ladder"), except on a table with the hlc_packed layout: there it
    /// refuses the open with the fix-it for every kit except the audit-layout
    /// ladder, whose hop converts the table. The audit log runs it again before
    /// each append, iterate and count, so a storage used inside an owner
    /// transaction or without a successful open still finds the table. An audit
    /// call made on a packed-layout database without a successful open fails here
    /// with a backend error from the index DDL, after the `reason` ALTER has added
    /// that column to a table from an older layout (harmless: the conversion hop
    /// adds it IF NOT EXISTS).
    static func ensureAuditTable(_ conn: PostgresConnection, logger: Logger) async throws {
        try await conn.executeSimple("""
            CREATE TABLE IF NOT EXISTS "_storagekit_audit" (
              "event_id" TEXT NOT NULL,
              "hlc" BIGINT NOT NULL,
              "physical_time" BIGINT NOT NULL,
              "logical_count" BIGINT NOT NULL,
              "node_id" BIGINT NOT NULL,
              "estate_uuid" TEXT NOT NULL,
              "row_id" TEXT NOT NULL,
              "verb" TEXT NOT NULL,
              "before_adjective" BIGINT,
              "before_operational" BIGINT,
              "before_provenance" BIGINT,
              "after_adjective" BIGINT NOT NULL,
              "after_operational" BIGINT NOT NULL,
              "after_provenance" BIGINT NOT NULL,
              "before_lattice_anchor" BIGINT,
              "after_lattice_anchor" BIGINT NOT NULL,
              "before_lattice_qid" BIGINT,
              "after_lattice_qid" BIGINT NOT NULL DEFAULT 0,
              "actor" TEXT NOT NULL,
              "reason" TEXT,
              PRIMARY KEY ("event_id", "hlc")
            )
            """, logger: logger)
        // An estate made before the reason column existed (#102) gains it here.
        try await conn.executeSimple("""
            ALTER TABLE "_storagekit_audit"
            ADD COLUMN IF NOT EXISTS "reason" TEXT
            """, logger: logger)
        try await conn.executeSimple(
            "CREATE INDEX IF NOT EXISTS \"_storagekit_audit_row_chrono\" ON \"_storagekit_audit\" (\"row_id\", \"physical_time\", \"logical_count\", \"node_id\")",
            logger: logger)
        try await conn.executeSimple(
            "CREATE INDEX IF NOT EXISTS \"_storagekit_audit_chrono\" ON \"_storagekit_audit\" (\"physical_time\", \"logical_count\", \"node_id\")",
            logger: logger)
    }
}
