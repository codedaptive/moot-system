//! Shared fixtures of the drop-owner checks: the kit and table names, the raw
//! SQL, the registry snapshot, the scratch storage and the catalog probe.

use super::*;

/// The kit that declares `shared_notes` and owns it.
pub(super) const OWNER_KIT: &str = "NotesOwnerKit";
/// The kit whose ladder drops `shared_notes` and does not own it.
pub(super) const DROPPING_KIT: &str = "NotesDroppingKit";
/// The table both kits name in their ladders.
pub(super) const TABLE: &str = "shared_notes";

/// Raw DDL that recreates `shared_notes`, with the physical layout the owner's
/// declaration produces.
pub(super) const CREATE_SQLITE: &str =
    "CREATE TABLE \"shared_notes\" (\"id\" TEXT NOT NULL, \"note\" TEXT NOT NULL, PRIMARY KEY (\"id\"))";

/// A statement that fails on `shared_notes`, so a hop after the earlier hops
/// fails.
pub(super) const FAILING_SQLITE: &str = "INSERT INTO \"shared_notes\" (\"no_such_column\") VALUES ('x')";

/// A statement that fails in the replay tests on a table no ladder creates. A
/// replay that drops `shared_notes` earlier in the same level would make
/// `FAILING_SQLITE` fail with "no such table" rather than on its column, so the
/// replay failure uses this statement, whose failure does not depend on the drop.
pub(super) const REPLAY_FAILING_SQLITE: &str = "INSERT INTO \"replay_missing_table\" (\"id\") VALUES ('x')";

/// The owning declaration's state at the moment a check runs: the declarations
/// in `Inner::schema.tables`, and the owner of each table in
/// `Inner::table_kit_ids`.
#[derive(Debug, PartialEq)]
pub(super) struct Registered {
    /// Each registered table as its `Debug` text. The declaration types derive
    /// `Debug` but not `PartialEq`, and the derived `Debug` lists every field in
    /// order, so equal text means equal declarations.
    pub(super) tables: Vec<String>,
    /// The owning kit of each table name.
    pub(super) owners: BTreeMap<String, String>,
}

/// Snapshot the registered declarations and owners between completed operations,
/// including inside transaction callbacks: transaction releases the inner mutex
/// before its callback. This helper locks that mutex, so it must not already be held.
pub(super) fn registered(storage: &SqliteStorage) -> Registered {
    let inner = storage.inner.lock().unwrap();
    Registered {
        tables: inner.schema.as_ref().map_or_else(Vec::new, |s| {
            s.tables.iter().map(|t| format!("{t:?}")).collect()
        }),
        owners: inner.table_kit_ids.clone(),
    }
}

/// `shared_notes`: a uuid key and a text note.
pub(super) fn shared_notes() -> TableDeclaration {
    TableDeclaration::new(
        TABLE,
        vec![ColumnDeclaration::uuid("id"), ColumnDeclaration::text("note")],
        vec!["id".to_string()],
    )
}

/// The `Debug` text of `shared_notes` as the owner registers it.
fn shared_notes_text() -> String {
    format!("{:?}", shared_notes())
}

/// The state a successful owner registration leaves: `shared_notes` as declared,
/// owned by `NotesOwnerKit`.
pub(super) fn owner_state() -> Registered {
    Registered {
        tables: vec![shared_notes_text()],
        owners: BTreeMap::from([(TABLE.to_string(), OWNER_KIT.to_string())]),
    }
}

/// A new SQLite storage on a scratch file. The returned value owns the scratch
/// directory and drops the storage (closing the connection) before the
/// directory is deleted.
pub(super) fn fresh_storage(tag: &str) -> Scratched<SqliteStorage> {
    let dir = ScratchDir::new(tag);
    let path = dir.file("estate.sqlite");
    let storage = SqliteStorage::new(EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Sqlite { path, busy_timeout_secs: 5.0 },
    ))
    .expect("sqlite storage");
    Scratched::new(storage, dir)
}

/// Whether `table` exists in the SQLite catalog. The check reads `sqlite_master`
/// rather than the registry, so it sees only the physical table. It takes the
/// connection lock, so it runs only between operations.
pub(super) fn physically_present(storage: &SqliteStorage, table: &str) -> bool {
    let inner = storage.inner.lock().unwrap();
    let count: i64 = inner
        .conn
        .query_row(
            "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = ?1",
            [table],
            |row| row.get(0),
        )
        .expect("the catalog query runs");
    count > 0
}
