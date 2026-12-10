//! The DDL of the storage's own tables and indexes, and the append-only trigger function.

// ─────────────────────────────────────────────────────────────────────
// DDL and schema emission for the PostgreSQL backend.
// ─────────────────────────────────────────────────────────────────────

pub(super) const META_TABLE: &str = r#"CREATE TABLE IF NOT EXISTS "_storagekit_meta" (
  "key" TEXT PRIMARY KEY,
  "value" TEXT NOT NULL
)"#;

pub(super) const BLOB_TABLE: &str = r#"CREATE TABLE IF NOT EXISTS "_storagekit_blobs" (
  "key" TEXT PRIMARY KEY NOT NULL,
  "bytes" BYTEA NOT NULL
)"#;

// `reason` is nullable TEXT — None persists as NULL; rows written without a
// reason read back as None. `apply_schema` adds `reason` and the two lattice
// qid columns to an existing non-packed table that lacks them.
pub(super) const AUDIT_TABLE: &str = r#"CREATE TABLE IF NOT EXISTS "_storagekit_audit" (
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
)"#;

// Chronological ordering index on the full-precision HLC columns; the packed
// `hlc` column is the PK dedup component only (HLC_PACKED_ORDER_UNSOUND).
pub(super) const AUDIT_INDEX: &str = r#"CREATE INDEX IF NOT EXISTS "_storagekit_audit_row_chrono" ON "_storagekit_audit" ("row_id", "physical_time", "logical_count", "node_id")"#;
pub(super) const AUDIT_DROP_PACKED_INDEX: &str = r#"DROP INDEX IF EXISTS "_storagekit_audit_row_hlc""#;
/// The estate-wide chronological index: `iterate`'s cursor read (`(physical_time, logical_count,
/// node_id) > (?, ?, ?) ORDER BY ... LIMIT n`) walks it from the cursor and stops at the limit.
/// Without it every page read sorted the whole log (a duty's audit fold read every audit row
/// several times per batch). Created on every open, so it reaches populated estates
/// without a version change.
pub(super) const AUDIT_CHRONO_INDEX: &str = r#"CREATE INDEX IF NOT EXISTS "_storagekit_audit_chrono" ON "_storagekit_audit" ("physical_time", "logical_count", "node_id")"#;

pub(super) const REJECT_MUTATION_FN: &str = r#"CREATE OR REPLACE FUNCTION "_storagekit_reject_mutation"()
RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'table % is append-only', TG_TABLE_NAME;
END;
$$ LANGUAGE plpgsql"#;
