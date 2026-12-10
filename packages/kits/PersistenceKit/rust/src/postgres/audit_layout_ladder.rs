//! `audit_layout_ladder`: the PostgreSQL audit-layout conversion hop and its refusal.

use super::*;

/// True when `_storagekit_audit` in the connection's schema has the packed layout that
/// ruling R-35 converts: a packed `hlc_packed`
/// column and no split HLC columns. Such a table is reached only through
/// `audit_layout_ladder`, which `mootx01 upgrade` migrates.
pub(super) const AUDIT_PACKED_LAYOUT_PROBE: &str = r#"SELECT 1 FROM information_schema.columns WHERE table_schema = current_schema() AND table_name = '_storagekit_audit' AND column_name = 'hlc_packed'"#;

/// The conversion hop: a packed-layout `_storagekit_audit` becomes the layout
/// `AUDIT_TABLE` declares, rows kept. The table also gains `reason`, which
/// open adds to every other audit table along with `before_lattice_qid` and
/// `after_lattice_qid`; here those two come from renaming `before_qid` and
/// `after_qid`. Guarded on `hlc_packed`, so it does nothing on a table that
/// already has the layout (every Rust-made estate, and a fresh one). The
/// split HLC columns are derived from the packed value with the
/// `HLC::packed` layout (node << 56 | logical << 40 |
/// physical & 0xFF_FFFF_FFFF; node is a signed byte), the same derivation the
/// SQLite backfill uses. `packed` keeps only 40 bits of physical time, so a
/// converted row's `physical_time` is that truncated value, not the original
/// milliseconds. Ids become uppercase TEXT, as `audit_params` writes them;
/// PostgreSQL casts a UUID to lowercase text, hence `upper`. Renaming
/// `hlc_packed` to `hlc` carries the primary key, which becomes
/// (`event_id`, `hlc`). The packed-value indexes are dropped and both
/// chronological indexes are created here, because the open-time index DDL is
/// skipped on a packed-layout table.
const AUDIT_PACKED_LAYOUT_CONVERSION: &str = r#"DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = current_schema()
             AND table_name = '_storagekit_audit' AND column_name = 'hlc_packed') THEN
    ALTER TABLE "_storagekit_audit" ADD COLUMN IF NOT EXISTS "reason" TEXT;
    ALTER TABLE "_storagekit_audit"
      ADD COLUMN "physical_time" BIGINT,
      ADD COLUMN "logical_count" BIGINT,
      ADD COLUMN "node_id" BIGINT;
    UPDATE "_storagekit_audit" SET
      "physical_time" = ("hlc_packed" & 1099511627775),
      "logical_count" = (("hlc_packed" >> 40) & 65535),
      "node_id" = CASE WHEN (("hlc_packed" >> 56) & 255) >= 128
                       THEN (("hlc_packed" >> 56) & 255) - 256
                       ELSE (("hlc_packed" >> 56) & 255) END;
    ALTER TABLE "_storagekit_audit"
      ALTER COLUMN "physical_time" SET NOT NULL,
      ALTER COLUMN "logical_count" SET NOT NULL,
      ALTER COLUMN "node_id" SET NOT NULL;
    DROP INDEX IF EXISTS "idx_audit_hlc";
    DROP INDEX IF EXISTS "idx_audit_row_id";
    ALTER TABLE "_storagekit_audit" RENAME COLUMN "hlc_packed" TO "hlc";
    ALTER TABLE "_storagekit_audit" RENAME COLUMN "before_adj" TO "before_adjective";
    ALTER TABLE "_storagekit_audit" RENAME COLUMN "before_op" TO "before_operational";
    ALTER TABLE "_storagekit_audit" RENAME COLUMN "before_prov" TO "before_provenance";
    ALTER TABLE "_storagekit_audit" RENAME COLUMN "after_adj" TO "after_adjective";
    ALTER TABLE "_storagekit_audit" RENAME COLUMN "after_op" TO "after_operational";
    ALTER TABLE "_storagekit_audit" RENAME COLUMN "after_prov" TO "after_provenance";
    ALTER TABLE "_storagekit_audit" RENAME COLUMN "before_udc" TO "before_lattice_anchor";
    ALTER TABLE "_storagekit_audit" RENAME COLUMN "before_qid" TO "before_lattice_qid";
    ALTER TABLE "_storagekit_audit" RENAME COLUMN "after_udc" TO "after_lattice_anchor";
    ALTER TABLE "_storagekit_audit" RENAME COLUMN "after_qid" TO "after_lattice_qid";
    ALTER TABLE "_storagekit_audit"
      ALTER COLUMN "event_id" TYPE TEXT USING upper("event_id"::text),
      ALTER COLUMN "estate_uuid" TYPE TEXT USING upper("estate_uuid"::text),
      ALTER COLUMN "row_id" TYPE TEXT USING upper("row_id"::text),
      ALTER COLUMN "after_lattice_qid" SET DEFAULT 0;
    CREATE INDEX IF NOT EXISTS "_storagekit_audit_row_chrono" ON "_storagekit_audit" ("row_id", "physical_time", "logical_count", "node_id");
    CREATE INDEX IF NOT EXISTS "_storagekit_audit_chrono" ON "_storagekit_audit" ("physical_time", "logical_count", "node_id");
  END IF;
END
$$"#;

/// The PostgreSQL audit-layout ladder (ruling R-35, PERSISTENCEKIT_SPEC B-10):
/// kit `AUDIT_LAYOUT_KIT_ID`, version 1, no tables, one hop 0 -> 1 that runs
/// `AUDIT_PACKED_LAYOUT_CONVERSION` on PostgreSQL and nothing on SQLite or
/// InMemory. `mootx01 upgrade` migrates it on a PostgreSQL estate, in the
/// hop's one transaction. On a packed-layout database every other
/// `open`/`migrate` refuses with a fix-it naming `mootx01 upgrade`; this
/// declaration is the one let through. On an estate already in the layout
/// the hop is a no-op that records version 1.
pub fn audit_layout_ladder() -> SchemaDeclaration {
    SchemaDeclaration::new(AUDIT_LAYOUT_KIT_ID, 1, Vec::new()).with_migrations(vec![
        crate::schema::Migration {
            from_version: 0,
            to_version: 1,
            operations: vec![crate::schema::SchemaOperation::Custom {
                sqlite: None,
                postgresql: Some(AUDIT_PACKED_LAYOUT_CONVERSION.to_string()),
            }],
        },
    ])
}

/// The refusal a packed-layout audit table gets from every open or migrate
/// other than `audit_layout_ladder`.
pub(super) fn audit_packed_layout_refusal() -> StorageError {
    StorageError::BackendUnavailable {
        reason: "the PostgreSQL audit table _storagekit_audit has the hlc_packed audit layout; \
                 run `mootx01 upgrade` to convert it (PERSISTENCEKIT_SPEC B-10)"
            .to_string(),
    }
}
