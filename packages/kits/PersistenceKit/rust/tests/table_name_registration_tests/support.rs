//! Shared setup for the table-name registration suite: tables, stores, probes and the ladder.

use persistence_kit::error::StorageError;
use persistence_kit::inmemory::InMemoryStorage;
use persistence_kit::schema::{ColumnDeclaration, Migration, SchemaDeclaration, SchemaOperation, TableDeclaration};
use persistence_kit::sqlite::SqliteStorage;
use persistence_kit::storage::{BackendConfiguration, EstateConfiguration};
use persistence_kit::Storage;
use uuid::Uuid;

pub(super) const KIT: &str = "TableNameRegistrationKit";

/// A table with a uuid key and a text column. The name is the only thing a
/// refusal test varies.
pub(super) fn table(name: &str) -> TableDeclaration {
    TableDeclaration::new(
        name,
        vec![ColumnDeclaration::uuid("id"), ColumnDeclaration::text("label")],
        vec!["id".to_string()],
    )
}

pub(super) fn schema(version: i32, tables: Vec<TableDeclaration>) -> SchemaDeclaration {
    SchemaDeclaration::new(KIT, version, tables)
}

/// The exact error a refusal must carry for `name`.
pub(super) fn refused(name: &str) -> StorageError {
    StorageError::InvalidIdentifier { name: name.to_string() }
}

pub(super) fn sqlite_at(path: &str) -> SqliteStorage {
    SqliteStorage::new(EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Sqlite { path: path.to_string(), busy_timeout_secs: 5.0 },
    ))
    .expect("sqlite storage")
}

pub(super) fn inmemory() -> InMemoryStorage {
    InMemoryStorage::new(EstateConfiguration::new(Uuid::new_v4(), BackendConfiguration::InMemory))
}

/// Whether `sqlite_master` lists a table named `name` in the database at
/// `path`. A read-only connection of its own, so the answer reflects what the
/// storage committed and nothing the probe could change. A database file that
/// does not exist holds no table.
pub(super) fn sqlite_has_table(path: &str, name: &str) -> bool {
    if !std::path::Path::new(path).exists() {
        return false;
    }
    let conn = persistence_kit::sqlite_open_v2(
        path,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    )
    .expect("SQLite initialization must succeed")
    .expect("open read-only probe connection");
    let count: i64 = conn
        .query_row(
            "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = ?1",
            [name],
            |row| row.get(0),
        )
        .expect("sqlite_master probe");
    count > 0
}

/// Whether the InMemory backend holds a table named `name`. `RowStore::count`
/// reports an unknown table as `InvalidQuery`; any other answer is a failure
/// of the probe itself.
pub(super) fn inmemory_has_table(storage: &InMemoryStorage, name: &str) -> bool {
    match storage.row_store().count(name, None) {
        Ok(_) => true,
        Err(StorageError::InvalidQuery { .. }) => false,
        other => panic!("count probe for {name:?} gave an unexpected answer: {other:?}"),
    }
}

/// Two hops over the existing `things` table. Hop one adds column `a` to
/// `things`, a valid name. Hop two adds column `x` to the table `a"b`.
pub(super) fn ladder_with_bad_hop_two() -> SchemaDeclaration {
    schema(20, vec![table("things")]).with_migrations(vec![
        Migration {
            from_version: 10,
            to_version: 19,
            operations: vec![SchemaOperation::AddColumn {
                table: "things".to_string(),
                column: ColumnDeclaration::text("a").nullable(),
            }],
        },
        Migration {
            from_version: 19,
            to_version: 20,
            operations: vec![SchemaOperation::AddColumn {
                table: r#"a"b"#.to_string(),
                column: ColumnDeclaration::text("x").nullable(),
            }],
        },
    ])
}

/// Whether the SQLite table `table` at `path` has a column named `column`.
pub(super) fn sqlite_has_column(path: &str, table: &str, column: &str) -> bool {
    let conn = persistence_kit::sqlite_open_v2(
        path,
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
    )
    .expect("SQLite initialization must succeed")
    .expect("open read-only probe connection");
    let count: i64 = conn
        .query_row(
            "SELECT count(*) FROM pragma_table_info(?1) WHERE name = ?2",
            [table, column],
            |row| row.get(0),
        )
        .expect("pragma_table_info probe");
    count > 0
}
