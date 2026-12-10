//! The migration ledger text and the schema merge on migrate.

use crate::common;
use common::ScratchDir;
use persistence_kit::{BackendConfiguration, EstateConfiguration, SqliteStorage, Storage};
use uuid::Uuid;

#[test]
fn migration_ledger_writes_canonical_text_and_normalizes_legacy_timestamps() {
    let scratch = ScratchDir::new("pk_migration_ledger");
    let path = scratch.path().join("estate.sqlite");
    let config = EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Sqlite {
            path: path.to_string_lossy().into_owned(),
            busy_timeout_secs: 5.0,
        },
    );
    let schema = persistence_kit::SchemaDeclaration::new("TestKit", 1, vec![]);

    let writer = SqliteStorage::new(config.clone()).expect("writer storage");
    writer.open(&schema).expect("writer schema open");
    drop(writer);
    let conn = persistence_kit::sqlite_open_v2(&path, rusqlite::OpenFlags::default())
        .expect("SQLite initialization must succeed").expect("raw writer read");
    let written: (String, String) = conn
        .query_row(
            "SELECT typeof(\"applied_at\"), \"applied_at\" FROM \"_storagekit_migrations\" WHERE \"kit_id\" = 'TestKit'",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .expect("written ledger row");
    assert!(
        written.0 == "text"
            && written.1.contains('T')
            && written.1.ends_with('Z')
            && written.1 != "1970-01-01T00:00:00.000Z",
        "new migration rows must be current canonical ISO-8601 TEXT; got {:?}",
        written
    );
    conn.execute_batch(
        "DROP TABLE \"_storagekit_migrations\";
         CREATE TABLE \"_storagekit_migrations\" (
             \"kit_id\" TEXT NOT NULL,
             \"version\" INTEGER NOT NULL,
             \"applied_at\" INTEGER NOT NULL,
             PRIMARY KEY (\"kit_id\")
         );
         INSERT INTO \"_storagekit_migrations\" (\"kit_id\", \"version\", \"applied_at\")
         VALUES ('TestKit', 1, 1700000123456);",
    )
    .expect("seed integer legacy migration table");
    drop(conn);

    let integer_legacy = SqliteStorage::new(config.clone()).expect("integer legacy storage");
    assert_eq!(
        integer_legacy.current_schema_version_for("TestKit").expect("legacy version read"),
        1,
        "version reader must accept a legacy INTEGER applied_at value"
    );
    integer_legacy.open(&schema).expect("normalize integer legacy timestamp");
    drop(integer_legacy);
    let conn = persistence_kit::sqlite_open_v2(&path, rusqlite::OpenFlags::default())
        .expect("SQLite initialization must succeed").expect("read normalized integer");
    let normalized_integer: (String, String) = conn
        .query_row(
            "SELECT typeof(\"applied_at\"), \"applied_at\" FROM \"_storagekit_migrations\" WHERE \"kit_id\" = 'TestKit'",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .expect("normalized integer ledger row");
    assert_eq!(
        normalized_integer,
        ("text".to_string(), "2023-11-14T22:15:23.456Z".to_string()),
        "schema application must normalize the legacy INTEGER timestamp once"
    );
    conn.execute(
        "UPDATE \"_storagekit_migrations\" SET \"applied_at\" = '1970-01-01T00:00:00.000Z' WHERE \"kit_id\" = 'TestKit'",
        [],
    )
    .expect("seed Rust epoch sentinel");
    drop(conn);

    let sentinel_legacy = SqliteStorage::new(config.clone()).expect("sentinel legacy storage");
    sentinel_legacy.open(&schema).expect("normalize sentinel timestamp");
    drop(sentinel_legacy);
    let conn = persistence_kit::sqlite_open_v2(&path, rusqlite::OpenFlags::default())
        .expect("SQLite initialization must succeed").expect("read normalized sentinel");
    let normalized_sentinel: (String, String) = conn
        .query_row(
            "SELECT typeof(\"applied_at\"), \"applied_at\" FROM \"_storagekit_migrations\" WHERE \"kit_id\" = 'TestKit'",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .expect("normalized sentinel ledger row");
    assert!(
        normalized_sentinel.0 == "text" && normalized_sentinel.1 != "1970-01-01T00:00:00.000Z",
        "the Rust epoch sentinel must be replaced once; got {:?}",
        normalized_sentinel
    );
    conn.execute(
        "UPDATE \"_storagekit_migrations\" SET \"applied_at\" = '2024-02-03T04:05:06.789Z' WHERE \"kit_id\" = 'TestKit'",
        [],
    )
    .expect("seed canonical timestamp");
    drop(conn);

    let canonical = SqliteStorage::new(config).expect("canonical storage");
    canonical.open(&schema).expect("reopen canonical timestamp");
    drop(canonical);
    let conn = persistence_kit::sqlite_open_v2(&path, rusqlite::OpenFlags::default())
        .expect("SQLite initialization must succeed").expect("read canonical timestamp");
    let preserved: String = conn
        .query_row(
            "SELECT \"applied_at\" FROM \"_storagekit_migrations\" WHERE \"kit_id\" = 'TestKit'",
            [],
            |row| row.get(0),
        )
        .expect("preserved canonical ledger row");
    assert_eq!(preserved, "2024-02-03T04:05:06.789Z");
    drop(conn);
}

// ─────────────────────────────────────────────────────────────────────────
// Schema merge on `migrate`.
//
// When a second `migrate()` call adds a new table (e.g. GeniusLocusKitMatrix
// adding `matrix_snapshot` to an open estate storage), the original schema's
// `apply_schema` merges each migration into `inner.schema`, so a later migrate
// keeps every earlier table's type hints.
//
// The test simulates the exact GLK pattern: open with a "drawer" schema
// containing a timestamp column, then migrate in a second "matrix" schema
// with a separate table. After migration, a drawer round-trip must decode
// the timestamp column as `TypedValue::Timestamp` (not `TypedValue::Text`).
// ─────────────────────────────────────────────────────────────────────

#[test]
fn migrate_preserves_primary_schema_timestamp_columns() {
    use persistence_kit::{
        ColumnDeclaration, SchemaDeclaration, Storage as _, TableDeclaration, TypedValue,
    };
    use std::collections::BTreeMap;

    // Open a fresh SQLite file.
    let scratch = ScratchDir::new("pk_schema_merge");
    let path = scratch.path().join("estate.sqlite");
    let config = EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Sqlite {
            path: path.to_string_lossy().into_owned(),
            busy_timeout_secs: 5.0,
        },
    );
    let storage = SqliteStorage::new(config).expect("open sqlite storage");

    // Primary schema: a table with a timestamp column (`filed_at`).
    // This represents the LocusKit drawer schema opened at estate provision.
    let primary_schema = SchemaDeclaration::new(
        "LocusKit",
        1,
        vec![TableDeclaration::new(
            "drawers",
            vec![
                ColumnDeclaration::uuid("row_id"),
                ColumnDeclaration::timestamp("filed_at"),
                ColumnDeclaration::text("content"),
            ],
            vec!["row_id".to_string()],
        )],
    );
    storage.open(&primary_schema).expect("open primary schema");

    // Insert a row with a Timestamp value so we can read it back.
    let now_secs: i64 = 1_700_000_000;
    let mut row: BTreeMap<String, TypedValue> = BTreeMap::new();
    row.insert("row_id".into(), TypedValue::Uuid(Uuid::new_v4()));
    row.insert("filed_at".into(), TypedValue::Timestamp(now_secs));
    row.insert("content".into(), TypedValue::Text("hello".into()));
    let _handle = storage.row_store().insert("drawers", row).expect("insert drawer row");

    // Secondary schema: a different table (the matrix snapshot table) with no
    // timestamp columns. This simulates the GeniusLocusKitMatrix `migrate` call
    // that must not erase the drawer type hints.
    let secondary_schema = SchemaDeclaration::new(
        "GeniusLocusKitMatrix",
        1,
        vec![TableDeclaration::new(
            "matrix_snapshot",
            vec![
                ColumnDeclaration::text("estate_id"),
                ColumnDeclaration::int("schema_version"),
                ColumnDeclaration::blob("snapshot"),
            ],
            vec!["estate_id".to_string()],
        )],
    );
    storage.migrate(&secondary_schema).expect("migrate secondary schema");

    // After migration: the drawer row must still decode `filed_at` as Timestamp.
    // The drawer's type hints must survive: a schema holding only the matrix table
    // would make `table_column_type("drawers", "filed_at")` return None, and the value
    // would decode as TypedValue::Text (the raw SQLite ISO8601 string).
    let rows = storage
        .row_store()
        .query("drawers", None, &[], Some(10), None)
        .expect("query after migrate");
    assert_eq!(rows.len(), 1, "expected one drawer row after migrate");
    let filed_at = rows[0].values.get("filed_at").expect("filed_at must be present");
    assert!(
        matches!(filed_at, TypedValue::Timestamp(_)),
        "filed_at must decode as Timestamp after migrate, got {:?}",
        filed_at
    );
    // Sanity-check the round-trip value.
    if let TypedValue::Timestamp(ts) = filed_at {
        assert_eq!(*ts, now_secs, "Timestamp round-trip must be exact");
    }
}
