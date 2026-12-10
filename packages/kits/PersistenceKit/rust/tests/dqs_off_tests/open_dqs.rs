//! Every production SQLite open, and an old-shape audit reopen, has double-quoted strings off.

use super::*;

/// Every production SQLite open turns double-quoted string literals off: a
/// file-backed storage, a keyed storage, and a shard. Each one is probed on its
/// own connection in DML (a read or INSERT) and DDL (a CHECK constraint).
#[test]
fn every_sqlite_open_turns_double_quoted_strings_off() {
    let dir = ScratchDir::new("pk_dqs_open");

    // Every probe runs, and all failures are reported together, so one red run
    // shows each connection's state.
    let mut failures: Vec<String> = Vec::new();

    let plain_path = dir.file("plain.sqlite");
    let plain = SqliteStorage::new(sqlite_config(&plain_path)).expect("open plain storage");
    plain.open(&items_schema("pk-dqs-plain")).expect("open plain schema");
    drop_probe_column(&plain_path, None);
    failures.extend(probe_failure("plain storage", &plain));

    let key = [0x5au8; 32];
    let keyed_path = dir.file("keyed.sqlite");
    let mut keyed_config = sqlite_config(&keyed_path);
    keyed_config.encryption_config = EstateEncryptionConfig::full_database_with_key(key.to_vec());
    let keyed = SqliteStorage::new(keyed_config).expect("open keyed storage");
    keyed.open(&items_schema("pk-dqs-keyed")).expect("open keyed schema");
    drop_probe_column(&keyed_path, Some(&key));
    failures.extend(probe_failure("keyed storage", &keyed));

    // A CHECK expression exercises DQS_DDL on each storage connection through
    // public schema opening; a raw connection would measure another handle.
    let ddl_probe = format!(r#"CREATE TABLE "dqs_ddl_probe" ("x" TEXT CHECK ("x" = "{PROBE}"))"#);
    let ddl_schema = SchemaDeclaration::new("pk-dqs-ddl-probe", 1, vec![])
        .with_migrations(vec![Migration {
            from_version: 0,
            to_version: 1,
            operations: vec![SchemaOperation::Custom { sqlite: Some(ddl_probe.clone()), postgresql: None }],
        }]);
    for (label, storage) in [("plain storage", &plain), ("keyed storage", &keyed)] {
        match storage.open(&ddl_schema) {
            Err(StorageError::MigrationFailed { reason, .. }) if reason.contains("no such column") => {}
            other => failures.push(format!("{label} DDL: an unresolved CHECK name must fail: {other:?}")),
        }
    }

    let shard = SqliteShard::create(&dir.file("estate.shard.sqlite"), plain.configuration())
        .expect("create shard");
    shard
        .exec(r#"CREATE TABLE "items" ("id" TEXT PRIMARY KEY NOT NULL, "a" TEXT)"#)
        .expect("shard table");
    if shard.exec(&format!(r#"INSERT INTO "items" ("id") VALUES ("{PROBE}")"#)).is_ok() {
        failures.push("shard INSERT: a double-quoted value was read as a string literal (DQS is on)".to_owned());
    }
    // DEFAULT "name" is accepted by SQLite's DEFAULT grammar independently of
    // DQS_DDL. A CHECK expression must resolve its quoted name as a column.
    if shard.exec(&ddl_probe).is_ok() {
        failures.push("shard DDL: an unresolved CHECK name was read as a string literal (DQS_DDL is on)".to_owned());
    }
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}

/// An estate whose `_storagekit_audit` has the old shape reopens through
/// `SqliteStorage::open`. The three full-precision columns are added and
/// backfilled from `hlc`, both packed indices are dropped, the chronological
/// indices are created, and the reopened production connection still has
/// double-quoted strings off.
#[test]
fn old_shape_audit_table_reopens_with_double_quoted_strings_off() {
    let dir = ScratchDir::new("pk_dqs_audit");
    let path = dir.file("estate.sqlite");
    // The shared bytes retain both packed indexes, unresolved chronological-index DDL, and the
    // original e0/e1 packed tuples. Only this private copy may be migrated or mutated.
    std::fs::copy(crate::historical_fixtures::fixture_path("OLD_SHAPE"), &path)
        .expect("copy the historical old-shape fixture");
    {
        let conn = raw_connection(&path);
        crate::historical_fixtures::assert_dqs(&conn, false, "old-shape consumer reopen");
    }

    let storage = SqliteStorage::new(sqlite_config(&path)).expect("open sqlite storage");
    storage.open(&items_schema("pk-dqs-audit")).expect("reopen the old-shape estate");

    let conn = raw_connection(&path);
    let columns = first_column(&conn, "SELECT name FROM pragma_table_info('_storagekit_audit')");
    for column in ["physical_time", "logical_count", "node_id"] {
        assert!(columns.iter().any(|c| c == column), "column {column} missing: {columns:?}");
    }

    let mut stmt = conn
        .prepare(r#"SELECT "event_id", "physical_time", "logical_count", "node_id" FROM "_storagekit_audit" ORDER BY "event_id""#)
        .expect("prepare backfill read");
    let backfilled: Vec<(String, i64, i64, i64)> = stmt
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
        .expect("query backfill")
        .map(|r| r.expect("row"))
        .collect();
    assert_eq!(
        backfilled,
        vec![
            ("e0".to_owned(), 1_000_000_000_000, 3, 7),
            ("e1".to_owned(), 42, 1, 2),
        ],
        "the new columns are backfilled from the packed hlc"
    );

    let indices = first_column(
        &conn,
        r#"SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = '_storagekit_audit'"#,
    );
    for dropped in ["_storagekit_audit_row_hlc", "_storagekit_audit_hlc"] {
        assert!(!indices.iter().any(|i| i == dropped), "packed index {dropped} survived: {indices:?}");
    }
    for created in ["_storagekit_audit_row_chrono", "_storagekit_audit_chrono"] {
        assert!(indices.iter().any(|i| i == created), "chronological index {created} missing: {indices:?}");
    }

    drop_probe_column(&path, None);
    if let Some(reason) = probe_failure("reopened storage", &storage) {
        panic!("{reason}");
    }

    // Exercise SQLite's stored-DDL reparse with the same DQS settings as the
    // production connection. An unresolved stored index breaks these operations
    // even when normal reads of the database work.
    drop(stmt);
    conn.set_db_config(rusqlite::config::DbConfig::SQLITE_DBCONFIG_DQS_DML, false)
        .expect("disable DQS_DML on the DDL probe connection");
    conn.set_db_config(rusqlite::config::DbConfig::SQLITE_DBCONFIG_DQS_DDL, false)
        .expect("disable DQS_DDL on the DDL probe connection");
    conn.execute_batch(r#"ALTER TABLE "items" RENAME COLUMN "b" TO "b_renamed""#)
        .expect("rename after audit repair with DQS off");
    conn.execute_batch(r#"ALTER TABLE "items" DROP COLUMN "b_renamed""#)
        .expect("drop after audit repair with DQS off");
    conn.execute_batch("VACUUM").expect("vacuum after audit repair with DQS off");
}
