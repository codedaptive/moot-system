//! The nil-start opens on a fresh database and the readers of what they registered, shared by the schema-registration tests.

use postgres::{Client, NoTls};

use super::common::TestDatabase;
use super::target_support::{failing_target, successful_target, TABLE};
use crate::cache_config::EstateCacheConfig;
use crate::postgres::{PostgresStorage, ESTATE_SCHEMA_NAME};
use crate::schema::SchemaDeclaration;
use crate::{BackendConfiguration, EstateConfiguration, Storage, StorageError};
use uuid::Uuid;

/// A fresh database for `test` from `PERSISTENCEKIT_PG_URL`, through
/// `persistence_kit::pg_test_support::TestDatabase` (re-exported by `common`),
/// or `None` after `pg_base_url` printed the skip line. Panics when the URL is missing and
/// `POSTGRES_TEST_REQUIRED` is "1", or when the server refuses the database.
fn fresh_database(test: &str) -> Option<TestDatabase> {
    TestDatabase::from_env(test)
}

/// An uncached storage on `url` with one pooled connection. Reads decode against
/// the registered declaration rather than a cached copy.
fn nil_start_storage(url: &str) -> PostgresStorage {
    let mut config = EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Postgresql {
            connection_string: url.to_string(),
            pool_size: 1,
            connection_timeout_secs: 5.0,
            idle_timeout_secs: 30.0,
        },
    );
    config.cache_config = EstateCacheConfig::disabled();
    PostgresStorage::new(config).expect("connect postgres")
}

/// Create the older `records` table on disk: the id and label of the first
/// layout, with no hop columns. The estate schema is created here as the storage
/// would create it, so the table lands in the same schema the open uses.
fn create_older_records_table(url: &str) {
    let mut admin = Client::connect(url, NoTls).expect("connect to the fresh database");
    admin
        .batch_execute(&format!(
            "CREATE SCHEMA IF NOT EXISTS \"{ESTATE_SCHEMA_NAME}\"; \
             CREATE TABLE \"{ESTATE_SCHEMA_NAME}\".\"{TABLE}\" \
             (\"id\" UUID NOT NULL, \"label\" TEXT NOT NULL, PRIMARY KEY (\"id\"))"
        ))
        .expect("create the older records table");
}

/// A storage and the database it runs on. Fields drop in declaration order, so
/// the storage closes its pool before the database is dropped.
pub(super) struct NilStart {
    pub(super) storage: PostgresStorage,
    pub(super) db: TestDatabase,
}

/// Open the failing target on a fresh database that holds the older `records`
/// table. The open must fail at version 3. `None` when `test` skips.
pub(super) fn open_failing_nil_start(test: &str) -> Option<NilStart> {
    let db = fresh_database(test)?;
    create_older_records_table(db.url());
    let storage = nil_start_storage(db.url());
    let opened = storage.open(&failing_target());
    assert!(
        matches!(&opened, Err(StorageError::MigrationFailed { version: 3, reason }) if reason.contains("no_such_column")),
        "the 2 -> 3 hop must fail at version 3 on the injected no_such_column: {opened:?}"
    );
    Some(NilStart { storage, db })
}

/// Open the successful target on a fresh database. The open must succeed.
/// `None` when `test` skips.
pub(super) fn open_successful_nil_start(test: &str) -> Option<NilStart> {
    let db = fresh_database(test)?;
    let storage = nil_start_storage(db.url());
    storage
        .open(&successful_target())
        .expect("a nil-start open with two committing hops succeeds");
    Some(NilStart { storage, db })
}

/// The declaration view the storage holds after its open.
pub(super) fn registered(storage: &PostgresStorage) -> SchemaDeclaration {
    storage
        .schema
        .lock()
        .unwrap()
        .schema
        .clone()
        .expect("a declaration is registered after the open")
}

/// The column names of `records` in a registered view, in declaration order.
pub(super) fn records_columns(declaration: &SchemaDeclaration) -> Vec<String> {
    declaration
        .tables
        .iter()
        .find(|t| t.name == TABLE)
        .expect("records is registered")
        .columns
        .iter()
        .map(|c| c.name.clone())
        .collect()
}

/// The physical column names of `records` in the estate schema, in column order.
pub(super) fn physical_records_columns(url: &str) -> Vec<String> {
    let mut client = Client::connect(url, NoTls).expect("connect to the fresh database");
    client
        .query(
            "SELECT column_name::text FROM information_schema.columns \
             WHERE table_schema::text = $1 AND table_name::text = $2 ORDER BY ordinal_position",
            &[&ESTATE_SCHEMA_NAME, &TABLE],
        )
        .expect("read the physical records columns")
        .iter()
        .map(|row| row.get::<_, String>(0))
        .collect()
}
