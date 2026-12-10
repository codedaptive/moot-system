//! DDL and repair SQL of the audit table and its indexes.

use super::*;

// Audit table, on the estate's on-disk format. Rust keeps the descriptive
// AuditEvent field names in memory but persists the short on-disk names.
// An older table with the long names is converted at open and migrate.
// `hlc` is the packed integer (PK); the three component columns preserve
// full-precision chronological ordering.
// `reason` is nullable TEXT — None persists as NULL; rows written without a
// reason read back as None.
pub(super) const AUDIT_TABLE: &str = r#"CREATE TABLE IF NOT EXISTS "_storagekit_audit" (
  "event_id" TEXT NOT NULL,
  "hlc" INTEGER NOT NULL,
  "physical_time" INTEGER NOT NULL DEFAULT 0,
  "logical_count" INTEGER NOT NULL DEFAULT 0,
  "node_id" INTEGER NOT NULL DEFAULT 0,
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
  "after_udc" INTEGER NOT NULL,
  "before_qid" INTEGER,
  "after_qid" INTEGER NOT NULL DEFAULT 0,
  "actor" TEXT NOT NULL,
  "reason" TEXT,
  PRIMARY KEY ("event_id", "hlc")
)"#;

// Ordering index on the full-precision HLC columns — the chronological key
// audit reads order by. The packed `hlc` column is NOT an ordering key: its
// field layout (node in the top byte, logical above physical) does not
// preserve HLC order; it remains only as the PK dedup component. Both
// packed-column indices are dropped at open and migrate after the HLC columns
// are ready.
pub(super) const AUDIT_INDEX: &str = r#"CREATE INDEX IF NOT EXISTS "_storagekit_audit_row_chrono" ON "_storagekit_audit" ("row_id", "physical_time", "logical_count", "node_id")"#;

pub(super) const AUDIT_DROP_PACKED_INDEXES: &str = r#"
DROP INDEX IF EXISTS "_storagekit_audit_row_hlc";
DROP INDEX IF EXISTS "_storagekit_audit_hlc";
"#;

// The open-time backfill and explicit chronology repair share this SET clause.
// Recovery is limited to the packed HLC's 40-bit physical time, 16-bit logical
// count and signed 8-bit node ID. SQLite right shifts sign-extend, so mask
// before recovering the signed node. Complete full-width tuples must not be
// passed through this lossy extraction by the explicit repair.
pub(super) const AUDIT_BACKFILL_FULL_HLC_SET: &str = r#"
SET "physical_time" = ("hlc" & 0xFFFFFFFFFF),
    "logical_count" = (("hlc" >> 40) & 0xFFFF),
    "node_id" = CASE WHEN (("hlc" >> 56) & 0xFF) >= 128
                     THEN (("hlc" >> 56) & 0xFF) - 256
                     ELSE (("hlc" >> 56) & 0xFF) END
"#;

// NULL in any split field requires whole-tuple recovery, even for packed zero.
// A complete physical-zero tuple with a nonzero logical or node field is intact.
pub(super) const AUDIT_CHRONOLOGY_REPAIR_PREDICATE: &str = r#"
"physical_time" IS NULL OR "logical_count" IS NULL OR "node_id" IS NULL
OR ("physical_time" = 0 AND "logical_count" = 0 AND "node_id" = 0 AND "hlc" != 0)
"#;

/// The estate-wide chronological index: `iterate`'s cursor read (`(physical_time, logical_count,
/// node_id) > (?, ?, ?) ORDER BY ... LIMIT n`) walks it from the cursor and stops at the limit.
/// Without it every page read sorted the whole log (a duty's audit fold read every audit row
/// several times per batch). Created on every open, so it reaches populated estates
/// without a version change.
pub(super) const AUDIT_CHRONO_INDEX: &str = r#"CREATE INDEX IF NOT EXISTS "_storagekit_audit_chrono" ON "_storagekit_audit" ("physical_time", "logical_count", "node_id")"#;
