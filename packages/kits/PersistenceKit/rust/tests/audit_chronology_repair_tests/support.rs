//! Repair estate setup: the chronological index names and DDL, the legacy table, temp estates and connections.

use persistence_kit::schema::SchemaDeclaration;
use persistence_kit::sqlite::SqliteStorage;
use persistence_kit::storage::{BackendConfiguration, EstateConfiguration};
use rusqlite::config::DbConfig;
use rusqlite::{Connection, OpenFlags};
use uuid::Uuid;
use crate::historical_fixtures;

pub(super) const CHRONO: &str = "_storagekit_audit_chrono";
pub(super) const ROW_CHRONO: &str = "_storagekit_audit_row_chrono";

/// The projection each chronological index must answer as a covering scan. The rowid is included so the
/// projection compares whole index entries; `row_id` leads the row index.
const CHRONO_COLUMNS: &str = r#"rowid, "physical_time", "logical_count", "node_id""#;
pub(super) const ROW_CHRONO_COLUMNS: &str = r#"rowid, "row_id", "physical_time", "logical_count", "node_id""#;

/// Both chronological indexes in the order the repair reports them: `_storagekit_audit_chrono` sorts
/// before `_storagekit_audit_row_chrono`.
pub(super) const INDEXES: [(&str, &str); 2] = [(CHRONO, CHRONO_COLUMNS), (ROW_CHRONO, ROW_CHRONO_COLUMNS)];

/// Default caller-supplied Unix epoch milliseconds for tests without a dedicated `now` vector.
/// Only unknown ledger sentinels take this instant; other integers normalize from their stored values.
pub(super) const REPAIR_NOW_MS: i64 = 1_700_000_000_123;

/// The shipped `AUDIT_TABLE` without the three HLC component columns, which the historical shape lacks.
/// `hlc` is nullable here on purpose: the NULL-packed refusal needs a row whose packed hlc is NULL, and
/// that row has to be insertable. The TEXT, REAL and BLOB refusals bind their values into the same column.
/// INTEGER affinity keeps a value that is not a whole number in its own storage class, so those rows reach
/// the repair as bound. The REAL vector is 0.5 because 5.0 would be stored as INTEGER.
pub(super) const LEGACY_TABLE: &str = r#"CREATE TABLE "_storagekit_audit" (
  "event_id" TEXT NOT NULL,
  "hlc" INTEGER,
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

/// The shipped chronological index DDL (`AUDIT_CHRONO_INDEX` and `AUDIT_INDEX`), copied so the historical
/// shape can be built while the component columns are absent.
pub(super) const CHRONO_DDL: &str = r#"CREATE INDEX "_storagekit_audit_chrono" ON "_storagekit_audit" ("physical_time", "logical_count", "node_id")"#;
pub(super) const ROW_CHRONO_DDL: &str = r#"CREATE INDEX "_storagekit_audit_row_chrono" ON "_storagekit_audit" ("row_id", "physical_time", "logical_count", "node_id")"#;

/// A temporary estate file, deleted together with its WAL and shared-memory companions.
pub(super) struct TempDb(pub(super) String);

impl TempDb {
    pub(super) fn new(tag: &str) -> Self {
        let name = format!("pk_chrono_{tag}_{}.db", Uuid::new_v4().simple());
        Self(std::env::temp_dir().join(name).to_string_lossy().into_owned())
    }
}

impl Drop for TempDb {
    fn drop(&mut self) {
        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{suffix}", self.0));
        }
    }
}

/// A routed DQS-off connection for fresh controls, copied-fixture mutations, and inspection.
/// The storage under test never shares it.
pub(super) fn raw(path: &str) -> Connection {
    persistence_kit::sqlite_open_v2(path, OpenFlags::default())
        .expect("SQLite initialization must succeed")
        .expect("raw open")
}

/// Opens the estate with `SqliteStorage::new` only. No schema pass runs, so the fixture keeps the shape
/// the test built.
pub(super) fn storage_at(path: &str) -> SqliteStorage {
    SqliteStorage::new(EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Sqlite { path: path.to_owned(), busy_timeout_secs: 5.0 },
    ))
    .expect("the estate file opens with SqliteStorage::new")
}

/// The schema for an ordinary open of a fresh estate, which creates the shipped audit table and indexes.
pub(super) fn audit_schema() -> SchemaDeclaration {
    SchemaDeclaration { kit_id: "PkChronoRepair".into(), version: 1, tables: Vec::new(), indices: Vec::new(), migrations: Vec::new() }
}

/// Copies historical bytes before any connection can mutate them, then reopens through the shipped
/// route. In particular, inspection and case-specific inserts must never touch the shared artifact.
pub(super) fn copy_historical_fixture(path: &str, variant: &str) -> Connection {
    std::fs::copy(historical_fixtures::fixture_path(variant), path).expect("copy historical fixture bytes");
    let conn = raw(path);
    historical_fixtures::assert_dqs(&conn, false, "historical consumer reopen");
    conn
}

/// Turns double-quoted strings off on a raw connection, as the storage connection runs them.
pub(super) fn dqs_off(conn: &Connection) {
    conn.set_db_config(DbConfig::SQLITE_DBCONFIG_DQS_DML, false).expect("DQS DML off");
    conn.set_db_config(DbConfig::SQLITE_DBCONFIG_DQS_DDL, false).expect("DQS DDL off");
}

/// Adds the three component columns. The default is the shipped `NOT NULL DEFAULT 0`. With `nullable`
/// set, the columns take no default and hold real SQL NULLs, which the recovery tests need.
pub(super) fn add_components(conn: &Connection, nullable: bool) {
    let definition = if nullable { "INTEGER" } else { "INTEGER NOT NULL DEFAULT 0" };
    for column in ["physical_time", "logical_count", "node_id"] {
        conn.execute_batch(&format!("ALTER TABLE \"_storagekit_audit\" ADD COLUMN \"{column}\" {definition}"))
            .expect("add a component column");
    }
}
