//! S-89 (T2): a later hop's failure leaves the registry matching the committed schema.

use persistence_kit::inmemory::InMemoryStorage;
use persistence_kit::{
    BackendConfiguration, EstateCacheConfig, EstateConfiguration, IsolationLevel, SqliteStorage,
    Storage, StorageError,
};
use uuid::Uuid;
use crate::common;
use common::{uncached_sqlite_storage, ScratchDir, TestDatabase};

use super::support::*;
use super::support_records::*;
use super::support_hop_targets::*;
use super::support_hop_asserts::*;

/// S-89 T2 (InMemory). The 1 -> 2 hop commits, and the 2 -> 3 hop fails at `tag`.
/// The registry keeps the committed hop's layout.
#[test]
fn inmemory_later_hop_failure_outside_transaction_keeps_committed_layout() {
    let storage = InMemoryStorage::with_estate(Uuid::new_v4());
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&storage);
    let failed = storage.migrate(&later_hop_target());
    assert!(
        matches!(failed, Err(StorageError::MigrationFailed { version: 3, .. })),
        "the 2 -> 3 hop fails at version 3: {failed:?}"
    );
    assert_later_hop_kept_committed_layout(&storage);
}

/// S-89 T2 (InMemory), caught and committed. The owner catches the 2 -> 3 failure
/// and commits, and the committed 1 -> 2 layout survives the commit.
#[test]
fn inmemory_later_hop_failure_caught_then_committed_keeps_committed_layout() {
    let storage = InMemoryStorage::with_estate(Uuid::new_v4());
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&storage);
    storage
        .transaction(IsolationLevel::Serializable, &mut |_| {
            let failed = storage.migrate(&later_hop_target());
            assert!(
                matches!(failed, Err(StorageError::MigrationFailed { version: 3, .. })),
                "the 2 -> 3 hop fails at version 3: {failed:?}"
            );
            Ok(())
        })
        .expect("the owner commits after catching the later-hop failure");
    assert_later_hop_kept_committed_layout(&storage);
}

/// S-89 T2 (SQLite). The 1 -> 2 savepoint is released, and the 2 -> 3 savepoint
/// rolls back at `tag`. The registry keeps the 1 -> 2 layout.
#[test]
fn sqlite_later_hop_failure_outside_transaction_keeps_committed_layout() {
    let storage = uncached_sqlite_storage!();
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&*storage);
    let failed = storage.migrate(&later_hop_target());
    assert!(
        matches!(failed, Err(StorageError::MigrationFailed { version: 3, .. })),
        "the 2 -> 3 hop fails at version 3: {failed:?}"
    );
    assert_later_hop_kept_committed_layout(&*storage);
}

/// S-89 T2 (SQLite), caught and committed. The owner catches the 2 -> 3 failure
/// inside its transaction and commits. The committed 1 -> 2 layout survives.
#[test]
fn sqlite_later_hop_failure_caught_then_committed_keeps_committed_layout() {
    let storage = uncached_sqlite_storage!();
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&*storage);
    storage
        .transaction(IsolationLevel::Serializable, &mut |_| {
            let failed = storage.migrate(&later_hop_target());
            assert!(
                matches!(failed, Err(StorageError::MigrationFailed { version: 3, .. })),
                "the 2 -> 3 hop fails at version 3: {failed:?}"
            );
            Ok(())
        })
        .expect("the owner commits after catching the later-hop failure");
    assert_later_hop_kept_committed_layout(&*storage);
}

/// S-89 T2 (PostgreSQL). The 1 -> 2 hop commits in its own BEGIN, and the 2 -> 3
/// hop fails at `tag` in its own BEGIN, so the committed 1 -> 2 layout stays.
#[test]
fn postgres_later_hop_failure_outside_transaction_keeps_committed_layout() {
    let Some(db) = TestDatabase::from_env("postgres_later_hop_failure_outside_transaction_keeps_committed_layout")
    else {
        return;
    };
    let storage = pg_uncached_storage(db.url());
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&storage);
    let failed = storage.migrate(&later_hop_target());
    assert!(
        matches!(failed, Err(StorageError::MigrationFailed { version: 3, .. })),
        "the 2 -> 3 hop fails at version 3: {failed:?}"
    );
    assert_later_hop_kept_committed_layout(&storage);
}

/// R-260: a fresh registry must not adopt columns that CREATE IF NOT EXISTS did
/// not create on the older physical table. InMemory has no on-disk state across
/// instances, so it has no reopened-estate twin.
#[test]
fn sqlite_later_hop_failure_on_reopened_estate_keeps_committed_layout() {
    let scratch = ScratchDir::new("pk_reopened_hop");
    let mut config = EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Sqlite {
            path: scratch.file("estate.sqlite"),
            busy_timeout_secs: 5.0,
        },
    );
    config.cache_config = EstateCacheConfig::disabled();
    {
        let first = SqliteStorage::new(config.clone()).expect("first SQLite instance");
        first.open(&records_v1()).expect("open records v1");
        seed_one_record(&first);
        first.close().expect("close first SQLite instance");
    }
    let reopened = SqliteStorage::new(config).expect("reopened SQLite instance");
    let failed = reopened.open(&later_hop_target());
    assert!(matches!(failed, Err(StorageError::MigrationFailed { version: 3, .. })),
        "the reopened 2 -> 3 hop must fail at version 3: {failed:?}");
    assert_records_lack(&reopened, &["score", "tag"], 1);
    assert_later_hop_kept_committed_layout(&reopened);

    // The probe only reads the existing fixture, so it opens read-only through
    // the kit's SQLite entry point (R-261) rather than creating anything.
    let raw = persistence_kit::sqlite_open_v2(
        scratch.file("estate.sqlite"),
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    )
    .expect("SQLite initialization must succeed")
    .expect("open read-only probe connection");
    let mut probe = raw.prepare("PRAGMA table_xinfo(\"records\")").expect("records columns");
    let physical_columns = probe.query_map([], |row| row.get::<_, String>(1))
        .expect("column names").collect::<rusqlite::Result<Vec<_>>>().expect("physical columns");
    assert_eq!(physical_columns, ["id", "name", "ref_id"]);

    // SQLite's SELECT * does not expose surplus registry entries. The matching
    // private regression in the SQLite backend's unit tests (under `sqlite/`)
    // asserts the exact registered column list.
    reopened.close().expect("close reopened SQLite instance");
}

/// R-260: PostgreSQL's explicit SELECT list is also a registry probe: it must
/// contain exactly the three committed columns, with their declared UUID types.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn postgres_later_hop_failure_on_reopened_estate_keeps_committed_layout() {
    let Some(db) = TestDatabase::from_env("postgres_later_hop_failure_on_reopened_estate_keeps_committed_layout")
    else { return; };
    with_reopened_pg_storage(db.url(), |first| {
        first.open(&records_v1()).expect("open records v1");
        seed_one_record(first);
    });
    with_reopened_pg_storage(db.url(), |reopened| {
        let failed = reopened.open(&later_hop_target());
        assert!(matches!(failed, Err(StorageError::MigrationFailed { version: 3, .. })),
            "the reopened 2 -> 3 hop must fail at version 3: {failed:?}");
        assert_eq!(reopened.current_schema_version_for(OWNER_KIT).unwrap(), 2);
        let rows = reopened.row_store().query("records", None, &[], None, None)
            .expect("reopened records query must succeed with only committed columns");
        assert_eq!(rows.len(), 1, "the seeded row survives reopening");
        assert_eq!(rows[0].values.keys().map(String::as_str).collect::<Vec<_>>(),
            vec!["id", "name", "ref_id"], "the explicit SELECT list is the committed registry layout");
        assert_later_hop_kept_committed_layout(reopened);
        let mut raw = postgres::Client::connect(db.url(), postgres::NoTls).expect("raw PostgreSQL connection");
        // This raw connection does not carry the pool's pinned estate search path.
        let physical_columns: Vec<String> = raw.query(
            "SELECT column_name::text FROM information_schema.columns WHERE table_schema = $1 AND table_name = 'records' ORDER BY ordinal_position",
            &[&persistence_kit::postgres::ESTATE_SCHEMA_NAME],
        ).expect("records columns").iter().map(|row| row.get(0)).collect();
        assert_eq!(physical_columns, ["id", "name", "ref_id"]);
    });
}
