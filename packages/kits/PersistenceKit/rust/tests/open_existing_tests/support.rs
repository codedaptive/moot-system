//! Shared setup for the open_existing suite: the kits, the legacy estate and the stores.

use crate::common::{ScratchDir, Scratched};
use std::collections::BTreeMap;
use persistence_kit::error::StorageError;
use persistence_kit::inmemory::InMemoryStorage;
use persistence_kit::schema::{
    ColumnDeclaration, Migration, SchemaDeclaration, SchemaOperation, TableDeclaration,
};
use persistence_kit::sqlite::SqliteStorage;
use persistence_kit::storage::{BackendConfiguration, EstateConfiguration};
use persistence_kit::types::TypedValue;
use persistence_kit::{EstateCacheConfig, PostgresStorage, Storage};
use uuid::Uuid;

/// The kit whose declaration `open_existing` registers. Its ledger row is
/// stamped at version 3.
pub(super) const KIT: &str = "legacy";

/// The kit that creates `legacy` with raw SQL in the legacy estate.
pub(super) const SETUP_KIT: &str = "setup";

/// A kit that registers `legacy` with a layout of its own, for the cross-kit
/// case.
pub(super) const OWNER_KIT: &str = "legacy_owner";

/// The raw DDL that creates `legacy(id TEXT, body TEXT)`. The same text runs on
/// SQLite and on PostgreSQL.
pub(super) const LEGACY_DDL: &str =
    r#"CREATE TABLE "legacy" ("id" TEXT NOT NULL, "body" TEXT, PRIMARY KEY ("id"))"#;

/// The raw seed that gives the reads a row to decode.
const LEGACY_SEED: &str = r#"INSERT INTO "legacy" ("id", "body") VALUES ('row-1', 'hello legacy')"#;

/// The body the seed writes.
pub(super) const BODY: &str = "hello legacy";

// ─────────────────────────────────────────────────────────────────
// Shared helpers
// ─────────────────────────────────────────────────────────────────

/// A `Custom` operation that runs `sql` on SQLite and on PostgreSQL.
pub(super) fn both(sql: &str) -> SchemaOperation {
    SchemaOperation::Custom { sqlite: Some(sql.to_string()), postgresql: Some(sql.to_string()) }
}

/// The legacy table as kit `legacy` declares it: a text id and a text body.
pub(super) fn legacy_table() -> TableDeclaration {
    TableDeclaration::new(
        "legacy",
        vec![ColumnDeclaration::text("id"), ColumnDeclaration::text("body")],
        vec!["id".to_string()],
    )
}

/// Kit `legacy` at `version`, declaring `legacy`.
pub(super) fn legacy_at(version: i32) -> SchemaDeclaration {
    SchemaDeclaration::new(KIT, version, vec![legacy_table()])
}

/// Kit `legacy` at `version` with no declared table. It stamps the version and
/// creates nothing.
pub(super) fn stamp_legacy(version: i32) -> SchemaDeclaration {
    SchemaDeclaration::new(KIT, version, vec![])
}

/// Kit `setup` at version 1. Its one hop creates `legacy` with raw SQL and
/// seeds a row. No declaration names the table.
fn setup_creates_legacy() -> SchemaDeclaration {
    SchemaDeclaration::new(SETUP_KIT, 1, vec![]).with_migrations(vec![Migration {
        from_version: 0,
        to_version: 1,
        operations: vec![both(LEGACY_DDL), both(LEGACY_SEED)],
    }])
}

/// Writes the legacy estate on `storage`: `legacy` exists with one row, and
/// kit `legacy` is stamped at version 3.
pub(super) fn write_legacy_estate(storage: &dyn Storage) {
    storage.open(&setup_creates_legacy()).expect("setup creates legacy with raw SQL");
    storage.open(&stamp_legacy(3)).expect("kit legacy is stamped at 3");
}

/// The refusal for a stored version that differs from the declared one.
pub(super) fn requires_migration() -> StorageError {
    StorageError::ConstraintViolation {
        detail: "frozen schema requires migration: legacy".to_string(),
    }
}

/// The refusal for a declared table, or column type, the estate does not hold.
pub(super) fn incomplete(table: &str) -> StorageError {
    StorageError::ConstraintViolation { detail: format!("frozen schema is incomplete: {table}") }
}

/// The row the InMemory case writes through the row store.
pub(super) fn seed_row() -> BTreeMap<String, TypedValue> {
    BTreeMap::from([
        ("id".to_string(), TypedValue::Text("row-1".to_string())),
        ("body".to_string(), TypedValue::Text(BODY.to_string())),
    ])
}

/// A SQLite storage over `path`, with the present-read cache off.
pub(super) fn sqlite_at(path: &str) -> SqliteStorage {
    let mut config = EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Sqlite { path: path.to_string(), busy_timeout_secs: 5.0 },
    );
    config.cache_config = EstateCacheConfig::disabled();
    SqliteStorage::new(config).expect("sqlite storage")
}

/// A SQLite storage in a scratch directory it owns. The directory is removed
/// when the value drops, after the storage closes its connection.
pub(super) fn sqlite_scratch(tag: &str) -> Scratched<SqliteStorage> {
    let dir = ScratchDir::new(tag);
    let path = dir.file("estate.sqlite");
    Scratched::new(sqlite_at(&path), dir)
}

pub(super) fn inmemory() -> InMemoryStorage {
    InMemoryStorage::new(EstateConfiguration::new(Uuid::new_v4(), BackendConfiguration::InMemory))
}

/// A PostgreSQL storage on `url`. Each test passes its own database.
pub(super) fn storage_at(url: &str) -> PostgresStorage {
    PostgresStorage::new(EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Postgresql {
            connection_string: url.to_string(),
            pool_size: 1,
            connection_timeout_secs: 5.0,
            idle_timeout_secs: 30.0,
        },
    ))
    .expect("connect postgres")
}
