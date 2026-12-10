//! Legacy-layout setup: packed-column indexes, the epoch sentinel, the older ledger and its readers.

use rusqlite::types::Value;
use rusqlite::{params, Connection};
use uuid::Uuid;

use super::support::LEGACY_TABLE;

// ---------------------------------------------------------------------------
// Legacy-layout repair (S-119, S-151, S-271): adds missing HLC and reason columns, drops the
// packed-column indexes, and normalizes legacy ledger timestamps, all in one idempotent transaction.
// ---------------------------------------------------------------------------

/// The `(row_id, hlc)` and `hlc` indexes that older schemas built on the packed column. The repair drops each.
pub(super) const HLC_INDEX: &str = "_storagekit_audit_hlc";
pub(super) const ROW_HLC_INDEX: &str = "_storagekit_audit_row_hlc";
pub(super) const HLC_DDL: &str = r#"CREATE INDEX "_storagekit_audit_hlc" ON "_storagekit_audit" ("hlc")"#;
pub(super) const ROW_HLC_DDL: &str = r#"CREATE INDEX "_storagekit_audit_row_hlc" ON "_storagekit_audit" ("row_id", "hlc")"#;

/// The unknown-instant sentinel: the epoch as the ledger's TEXT form.
pub(super) const EPOCH_TEXT: &str = "1970-01-01T00:00:00.000Z";

/// The refusal reason for a `now` that formats to the epoch sentinel (S-274).
pub(super) const EPOCH_NOW_REASON: &str = "audit chronology repair now must not format to the epoch sentinel";

/// The blob table the outer-rollback test's caller writes to, and that write's key.
pub(super) const BLOB_DDL: &str = r#"CREATE TABLE "_storagekit_blobs" ("key" TEXT PRIMARY KEY NOT NULL, "bytes" BLOB NOT NULL)"#;
pub(super) const OUTER_KEY: &str = "outer_write";

/// The legacy audit table without its `reason` column, the shape before reason was added.
pub(super) fn legacy_without_reason() -> String {
    let ddl = LEGACY_TABLE.replace("  \"reason\" TEXT,\n", "");
    assert!(!ddl.contains("\"reason\""), "the reason column is removed from the legacy table");
    ddl
}

/// Creates the migration ledger in its older shape, where `applied_at` is INTEGER. Without TEXT affinity an
/// integer epoch stays an integer, which is the shape the normalization reads.
pub(super) fn create_legacy_ledger(conn: &Connection) {
    conn.execute_batch(
        r#"CREATE TABLE "_storagekit_migrations" (
  "kit_id" TEXT NOT NULL,
  "version" INTEGER NOT NULL,
  "applied_at" INTEGER NOT NULL,
  PRIMARY KEY ("kit_id")
)"#,
    )
    .expect("legacy migration ledger");
}

/// Inserts a ledger row whose `applied_at` is `applied`, in whatever storage class it has.
pub(super) fn insert_ledger(conn: &Connection, kit: &str, applied: Value) {
    conn.execute(
        r#"INSERT INTO "_storagekit_migrations" ("kit_id", "version", "applied_at") VALUES (?1, 1, ?2)"#,
        params![kit, applied],
    )
    .expect("insert a ledger row");
}

/// Every ledger row's `applied_at`, in kit order, read in its stored storage class.
pub(super) fn applied_at(conn: &Connection) -> Vec<(String, Value)> {
    let mut stmt = conn
        .prepare(r#"SELECT "kit_id", "applied_at" FROM "_storagekit_migrations" ORDER BY "kit_id""#)
        .expect("prepare the ledger read");
    stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Value>(1)?)))
        .expect("query the ledger")
        .map(|row| row.expect("ledger row"))
        .collect()
}

/// The names of every index on the audit table, in name order.
pub(super) fn audit_index_names(conn: &Connection) -> Vec<String> {
    let mut stmt = conn
        .prepare(r#"SELECT "name" FROM sqlite_master WHERE type = 'index' AND "tbl_name" = '_storagekit_audit' ORDER BY "name""#)
        .expect("prepare the index list");
    stmt.query_map([], |r| r.get::<_, String>(0))
        .expect("query the index list")
        .map(|name| name.expect("index name"))
        .collect()
}

/// True when the file holds a table named `name`.
pub(super) fn table_exists(conn: &Connection, name: &str) -> bool {
    conn.query_row(
        "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?1",
        params![name],
        |r| r.get::<_, i64>(0),
    )
    .expect("count the table")
        > 0
}

/// A row's stored packed hlc in its SQLite storage class, read with `NOT INDEXED`.
pub(super) fn packed_value(conn: &Connection, event: Uuid) -> Value {
    conn.query_row(
        r#"SELECT "hlc" FROM "_storagekit_audit" NOT INDEXED WHERE "event_id" = ?1"#,
        params![event.to_string()],
        |r| r.get::<_, Value>(0),
    )
    .expect("the stored packed hlc")
}

/// The estate file's bytes and its write-ahead log's. A WAL-mode commit writes the log, so a file-level check
/// reads both.
pub(super) fn file_bytes(path: &str) -> (Vec<u8>, Vec<u8>) {
    let main = std::fs::read(path).expect("read the estate file");
    let wal = std::fs::read(format!("{path}-wal")).unwrap_or_default();
    (main, wal)
}
