//! Shared fixtures for the projection tests: the vectors, the `items` table, its rows, one estate per backend.

use crate::common;
use std::collections::{BTreeMap, HashSet};
use common::{ScratchDir, Scratched, TestDatabase};
use persistence_kit::inmemory::InMemoryStorage;
use persistence_kit::{
    BackendConfiguration, ColumnDeclaration, EstateCacheConfig, EstateConfiguration,
    PostgresStorage, SchemaDeclaration, SqliteStorage, Storage, TableDeclaration, TypedValue,
    ESTATE_SCHEMA_NAME,
};
use uuid::Uuid;

/// The name no declaration holds. The physical `items` table of the SQLite and
/// PostgreSQL fixtures holds it too, outside the declaration.
pub(super) const UNDECLARED: &str = "ghost";

/// The projection every refusal test names: one declared column, then the
/// undeclared one, so a refusal must name the second and not the first.
pub(super) const COLUMNS: [&str; 2] = ["label", UNDECLARED];

/// The declared-column projection used by the row-store twins.
pub(super) const DECLARED_ONLY: [&str; 2] = ["id", "label"];

/// The `(id, label)` pairs of the two fixture rows, in key order.
pub(super) const PAIRS: [(&str, &str); 2] = [("r1", "alpha"), ("r2", "bravo")];

/// The pinned refusal text for `items.ghost` (S-190, the same in both ports).
pub(super) const REFUSAL_TEXT: &str = "projected read refused: table items does not declare column ghost";

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

/// The declaration every fixture opens: `items(id TEXT PRIMARY KEY, label TEXT)`.
pub(super) fn items_schema() -> SchemaDeclaration {
    SchemaDeclaration::new(
        "UndeclaredProjectionKit",
        1,
        vec![TableDeclaration::new(
            "items",
            vec![ColumnDeclaration::text("id"), ColumnDeclaration::text("label")],
            vec!["id".to_owned()],
        )],
    )
}

/// The two rows every fixture holds.
pub(super) fn rows() -> Vec<BTreeMap<String, TypedValue>> {
    PAIRS
        .iter()
        .map(|(id, label)| {
            BTreeMap::from([
                ("id".to_owned(), TypedValue::Text((*id).to_owned())),
                ("label".to_owned(), TypedValue::Text((*label).to_owned())),
            ])
        })
        .collect()
}

/// A raw SQLite connection on the file at `path`, for fixture DDL only.
pub(super) fn raw_sqlite(path: &str) -> rusqlite::Connection {
    persistence_kit::sqlite_open_v2(path, rusqlite::OpenFlags::default())
        .expect("SQLite initialization must succeed")
        .expect("raw open")
}

/// A plaintext SQLite estate with `items` and its two rows. The undeclared name
/// is physically present, but projected reads refuse it against the declaration.
pub(super) fn sqlite_estate() -> Scratched<SqliteStorage> {
    let dir = ScratchDir::new("pk_undeclared_sqlite");
    let path = dir.file("estate.sqlite");
    let mut config = EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Sqlite { path: path.clone(), busy_timeout_secs: 5.0 },
    );
    config.cache_config = EstateCacheConfig::disabled();
    let storage = SqliteStorage::new(config).expect("open sqlite storage");
    storage.open(&items_schema()).expect("open schema");
    for row in rows() {
        storage.row_store().insert("items", row).expect("insert");
    }
    raw_sqlite(&path)
        .execute_batch(r#"ALTER TABLE "items" ADD COLUMN "ghost" TEXT; UPDATE "items" SET "ghost" = 'g'"#)
        .expect("add the undeclared column physically");
    Scratched::new(storage, dir)
}

/// A PostgreSQL estate on a database of the case's own, with `items`, its two
/// rows, and the undeclared name physically present (as `sqlite_estate`).
pub(super) fn postgres_estate(db: &TestDatabase) -> PostgresStorage {
    let mut config = EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Postgresql {
            connection_string: db.url().to_string(),
            pool_size: 2,
            connection_timeout_secs: 5.0,
            idle_timeout_secs: 30.0,
        },
    );
    config.cache_config = EstateCacheConfig::disabled();
    let storage = PostgresStorage::new(config).expect("connect postgres");
    storage.open(&items_schema()).expect("open schema");
    for row in rows() {
        storage.row_store().insert("items", row).expect("insert");
    }
    let mut client = postgres::Client::connect(db.url(), postgres::NoTls).expect("raw client");
    client
        .batch_execute(&format!(
            r#"ALTER TABLE "{ns}"."items" ADD COLUMN "ghost" TEXT; UPDATE "{ns}"."items" SET "ghost" = 'g'"#,
            ns = ESTATE_SCHEMA_NAME
        ))
        .expect("add the undeclared column physically");
    storage
}

/// An InMemory estate with `items` and its two rows.
pub(super) fn inmemory_estate() -> InMemoryStorage {
    let storage =
        InMemoryStorage::new(EstateConfiguration::new(Uuid::new_v4(), BackendConfiguration::InMemory));
    storage.open(&items_schema()).expect("open schema");
    for row in rows() {
        storage.row_store().insert("items", row).expect("insert");
    }
    storage
}

/// The declared names of `items`: `id` and `label`.
pub(super) fn declared() -> HashSet<String> {
    ["id", "label"].iter().map(|s| s.to_string()).collect()
}

/// A column list from string literals.
pub(super) fn names(list: &[&str]) -> Vec<String> {
    list.iter().map(|s| s.to_string()).collect()
}
