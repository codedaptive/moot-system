//! Schema evolution evicts the PostgreSQL storage's own row-store cache.
//!
//! PostgreSQL twins of the SQLite and InMemory tests in
//! `src/migrate_cache_eviction_tests/`. The crate-private probe is not
//! reachable from an integration test, so warmth is shown through the public
//! API. A second instance with caching off rewrites the note. The warm
//! instance's invalidator never sees that write, so a read that still answers
//! the seeded note comes from the hot tier.
//!
//! No sleeps and no polls. Each instance is closed before the next one opens on
//! the same database, so no invalidator applies a seed change after the warm
//! read.
//!
//! Live only when PERSISTENCEKIT_PG_URL names a scratch server.

use crate::common;

use common::TestDatabase;
use persistence_kit::schema::{
    ColumnDeclaration, Migration, SchemaDeclaration, SchemaOperation, TableDeclaration,
};
use persistence_kit::types::{Column, StorageRow, TypedValue};
use persistence_kit::{
    BackendConfiguration, EstateCacheConfig, EstateConfiguration, PostgresStorage, RowStore,
    Storage, StoragePredicate,
};
use std::collections::BTreeMap;
use uuid::Uuid;

const KIT_ID: &str = "migrate-evict-pg";

fn cache_on() -> EstateCacheConfig {
    EstateCacheConfig::new(true, 10_000_000, 2)
}

fn pg_config(url: &str, estate: Uuid, cache: EstateCacheConfig) -> EstateConfiguration {
    let backend = BackendConfiguration::Postgresql {
        connection_string: url.to_string(),
        pool_size: 2,
        connection_timeout_secs: 5.0,
        idle_timeout_secs: 30.0,
    };
    let mut config = EstateConfiguration::new(estate, backend);
    config.cache_config = cache;
    config
}

/// `items` with a key, a value and a nullable `note` that a later hop drops.
fn items_table(with_note: bool) -> TableDeclaration {
    let mut columns = vec![ColumnDeclaration::uuid("id"), ColumnDeclaration::text("val")];
    if with_note {
        columns.push(ColumnDeclaration::text("note").nullable());
    }
    TableDeclaration::new("items", columns, vec!["id".to_string()])
}

fn items_v1() -> SchemaDeclaration {
    SchemaDeclaration::new(KIT_ID, 1, vec![items_table(true)])
}

fn drop_note_hop() -> Migration {
    Migration {
        from_version: 1,
        to_version: 2,
        operations: vec![SchemaOperation::DropColumn {
            table: "items".to_string(),
            column_name: "note".to_string(),
        }],
    }
}

/// Version 2: `note` dropped by the 1 -> 2 hop.
fn items_v2() -> SchemaDeclaration {
    SchemaDeclaration::new(KIT_ID, 2, vec![items_table(false)])
        .with_migrations(vec![drop_note_hop()])
}

/// Version 3 whose second hop cannot apply: `no_such_table` is not declared, so
/// the 2 -> 3 AddColumn fails after the 1 -> 2 DropColumn has run.
fn items_v3_broken() -> SchemaDeclaration {
    SchemaDeclaration::new(KIT_ID, 3, vec![items_table(false)]).with_migrations(vec![
        drop_note_hop(),
        Migration {
            from_version: 2,
            to_version: 3,
            operations: vec![SchemaOperation::AddColumn {
                table: "no_such_table".to_string(),
                column: ColumnDeclaration::text("x").nullable(),
            }],
        },
    ])
}

fn seed_row(id: Uuid) -> BTreeMap<String, TypedValue> {
    BTreeMap::from([
        ("id".to_string(), TypedValue::Uuid(id)),
        ("val".to_string(), TypedValue::Text("kept".to_string())),
        ("note".to_string(), TypedValue::Text("stale-note".to_string())),
    ])
}

fn id_predicate(id: Uuid) -> StoragePredicate {
    StoragePredicate::Eq(Column::new("items", "id"), TypedValue::Uuid(id))
}

/// Row `id` as read through `rows`. Panics unless exactly one row answers.
fn read_row(rows: &dyn RowStore, id: Uuid) -> StorageRow {
    let mut found = rows
        .query("items", Some(&id_predicate(id)), &[], None, None)
        .expect("query by id");
    assert_eq!(found.len(), 1, "row {id} is present exactly once");
    found.remove(0)
}

/// The `note` of row `id` as read through `rows`, or `None` when absent.
fn read_note(rows: &dyn RowStore, id: Uuid) -> Option<String> {
    match read_row(rows, id).values.get("note") {
        Some(TypedValue::Text(s)) => Some(s.clone()),
        _ => None,
    }
}

/// Seeds row `id` through one instance, then opens a warm instance with caching
/// on, and warms the row. A third instance with caching off rewrites the note.
/// The warm instance's invalidator never sees that write, so the warm read still
/// answers the seeded note only if the hot tier holds the row.
fn seed_then_warm(db: &TestDatabase, estate: Uuid, id: Uuid) -> PostgresStorage {
    let seed = PostgresStorage::new(pg_config(db.url(), estate, cache_on()))
        .expect("construct seed storage");
    seed.open(&items_v1()).expect("open v1 on the seed instance");
    seed.row_store().insert("items", seed_row(id)).expect("seed row");
    seed.close().expect("close the seed instance: joins its invalidator");
    drop(seed);

    let warm = PostgresStorage::new(pg_config(db.url(), estate, cache_on()))
        .expect("construct warm storage");
    warm.open(&items_v1()).expect("open v1 on the warm instance");
    assert_eq!(
        read_note(&*warm.row_store(), id),
        Some("stale-note".to_string()),
        "precondition: the warm read sees the seeded note"
    );

    let foreign = PostgresStorage::new(pg_config(db.url(), estate, EstateCacheConfig::disabled()))
        .expect("construct foreign storage");
    foreign.open(&items_v1()).expect("open v1 on the foreign instance");
    let changed = foreign
        .row_store()
        .update(
            "items",
            BTreeMap::from([("note".to_string(), TypedValue::Text("foreign-note".to_string()))]),
            &id_predicate(id),
        )
        .expect("foreign write");
    assert_eq!(changed, 1, "the foreign write changes row {id}");

    assert_eq!(
        read_note(&*warm.row_store(), id),
        Some("stale-note".to_string()),
        "precondition: the warm entry still answers the seeded note after a foreign \
         write, so row {id} is in the hot tier before the schema change"
    );
    warm
}

/// The row after a schema change that dropped `note`: no `note` column, and the
/// surviving `val` still reads.
fn assert_note_gone(rows: &dyn RowStore, id: Uuid, what: &str) {
    let after = read_row(rows, id);
    assert!(
        !after.values.contains_key("note"),
        "{what}: the schema change must evict the warm row, but the read still carries \
         the dropped note column: {:?}",
        after.values
    );
    assert_eq!(
        after.values.get("val"),
        Some(&TypedValue::Text("kept".to_string())),
        "{what}: the surviving val column still reads"
    );
}

/// PostgreSQL. The warm instance migrates v1 to v2, which drops `note`. The read
/// through the same row store must not carry the dropped column.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn migrate_drop_column_evicts_cached_row_postgres() {
    let Some(db) = TestDatabase::from_env("migrate_drop_column_evicts_cached_row_postgres") else {
        return;
    };
    let estate = Uuid::new_v4();
    let id = Uuid::new_v4();
    let warm = seed_then_warm(&db, estate, id);

    warm.migrate(&items_v2()).expect("migrate v1 to v2: drop note");

    assert_note_gone(&*warm.row_store(), id, "postgres migrate");
}

/// PostgreSQL. The 1 -> 2 DropColumn commits in its own hop transaction; the
/// 2 -> 3 hop fails. `migrate` returns the error, and the warm row must still be
/// evicted.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn migrate_failure_after_committed_hop_evicts_cached_row_postgres() {
    let Some(db) =
        TestDatabase::from_env("migrate_failure_after_committed_hop_evicts_cached_row_postgres")
    else {
        return;
    };
    let estate = Uuid::new_v4();
    let id = Uuid::new_v4();
    let warm = seed_then_warm(&db, estate, id);

    let failed = warm.migrate(&items_v3_broken());
    assert!(
        failed.is_err(),
        "the 2 -> 3 hop targets no_such_table and must fail; got {failed:?}"
    );

    assert_note_gone(&*warm.row_store(), id, "postgres failed migrate");
}

/// PostgreSQL. Opening the same storage at v2 runs the 1 -> 2 DropColumn hop
/// through the open-time migration, while the row is warm.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn open_schema_migration_evicts_cached_row_postgres() {
    let Some(db) = TestDatabase::from_env("open_schema_migration_evicts_cached_row_postgres") else {
        return;
    };
    let estate = Uuid::new_v4();
    let id = Uuid::new_v4();
    let warm = seed_then_warm(&db, estate, id);

    warm.open(&items_v2())
        .expect("open at v2 runs the 1 -> 2 DropColumn hop");

    assert_note_gone(&*warm.row_store(), id, "postgres open-time migration");
}
