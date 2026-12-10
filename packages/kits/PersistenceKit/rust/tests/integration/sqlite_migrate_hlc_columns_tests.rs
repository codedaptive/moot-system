use crate::audit_table_exists_tests::schema;
use crate::common::ScratchDir;
use persistence_kit::{BackendConfiguration, EstateConfiguration, SqliteStorage, Storage};
use uuid::Uuid;

#[test]
fn migrate_backfills_hlc_columns_without_open() {
    let scratch = ScratchDir::new("migrate_hlc_columns");
    let migrated = scratch.file("migrated.sqlite");
    let opened = scratch.file("opened.sqlite");
    let fixture = r#"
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
  PRIMARY KEY ("event_id", "hlc")
);
CREATE INDEX IF NOT EXISTS "_storagekit_audit_row_hlc" ON "_storagekit_audit" ("row_id", "hlc");
CREATE INDEX IF NOT EXISTS "_storagekit_audit_hlc" ON "_storagekit_audit" ("hlc");
INSERT INTO "_storagekit_audit"
  ("event_id", "hlc", "estate_uuid", "row_id", "verb", "after_adj", "after_op",
   "after_pv", "after_udc", "after_qid", "actor", "reason") VALUES
  ('a', 1000, 'estate', 'row', 'update', 0, 0, 0, 0, 0, 'actor', NULL),
  ('b', 72059793061185488, 'estate', 'row', 'update', 0, 0, 0, 0, 0, 'actor', NULL),
  ('c', 9223370937466604821, 'estate', 'row', 'update', 0, 0, 0, 0, 0, 'actor', NULL);
"#;
    for path in [&migrated, &opened] {
        let db = rusqlite::Connection::open(path).unwrap();
        db.execute_batch(fixture).unwrap();
    }
    for (path, migrate) in [(&migrated, true), (&opened, false)] {
        let storage = SqliteStorage::new(EstateConfiguration::new(Uuid::new_v4(),
            BackendConfiguration::Sqlite { path: path.clone(), busy_timeout_secs: 5.0 })).unwrap();
        if migrate { storage.migrate(&schema()).unwrap(); }
        else { storage.open(&schema()).unwrap(); }
        storage.close().unwrap();
    }
    let db = rusqlite::Connection::open(&migrated).unwrap();
    let columns: Vec<String> = db.prepare("PRAGMA table_info('_storagekit_audit')").unwrap()
        .query_map([], |row| row.get(1)).unwrap().map(Result::unwrap).collect();
    for name in ["physical_time", "logical_count", "node_id"] {
        assert!(columns.iter().any(|column| column == name), "missing column {name}");
    }
    let count: i64 = db.query_row("SELECT count(*) FROM _storagekit_audit", [], |row| row.get(0)).unwrap();
    assert_eq!(count, 3);
    for name in ["_storagekit_audit_row_chrono", "_storagekit_audit_chrono"] {
        let count: i64 = db.query_row(
            "SELECT count(*) FROM sqlite_master WHERE type = 'index' AND name = ?1",
            [name], |row| row.get(0)).unwrap();
        assert_eq!(count, 1, "missing index {name}");
    }
    for (name, expected) in [
        ("_storagekit_audit_chrono", vec!["physical_time", "logical_count", "node_id"]),
        ("_storagekit_audit_row_chrono", vec!["row_id", "physical_time", "logical_count", "node_id"]),
    ] {
        let columns: Vec<String> = db.prepare(&format!("PRAGMA index_info('{name}')")).unwrap()
            .query_map([], |row| row.get(2)).unwrap().map(Result::unwrap).collect();
        assert_eq!(columns, expected, "index {name}");
    }
    let rows = |db: &rusqlite::Connection| -> Vec<(String, i64, i64, i64)> {
        db.prepare("SELECT event_id, physical_time, logical_count, node_id FROM _storagekit_audit ORDER BY event_id").unwrap()
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))).unwrap()
            .map(Result::unwrap).collect()
    };
    let migrated_rows = rows(&db);
    assert_eq!(migrated_rows, vec![
        ("a".into(), 1000, 0, 0),
        ("b".into(), 2000, 2, 1),
        ("c".into(), 123456789, 65535, 127),
    ]);
    let open_db = rusqlite::Connection::open(&opened).unwrap();
    assert_eq!(migrated_rows, rows(&open_db));
}
