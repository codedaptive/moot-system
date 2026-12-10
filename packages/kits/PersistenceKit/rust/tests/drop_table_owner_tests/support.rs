//! Setup for the DropTable owner tests: the kit and table names, the fixed SQL, the seeded row and the read checks.

use super::*;

/// The kit that declares `shared_notes` and owns it.
pub(super) const OWNER_KIT: &str = "NotesOwnerKit";
/// The kit whose ladder drops `shared_notes` and does not own it.
pub(super) const DROPPING_KIT: &str = "NotesDroppingKit";
/// The table both kits name in their ladders.
pub(super) const TABLE: &str = "shared_notes";

/// Raw DDL that recreates `shared_notes` with the physical layout the owner's
/// declaration produces. A Custom statement does not touch the registry, so
/// the typed read observes the owner's surviving declaration, not a new registration.
pub(super) const CREATE_SQLITE: &str =
    "CREATE TABLE \"shared_notes\" (\"id\" TEXT NOT NULL, \"note\" TEXT NOT NULL, PRIMARY KEY (\"id\"))";

/// A statement that fails on `shared_notes`: the column does not exist. It makes
/// a hop fail after the earlier hops have committed.
pub(super) const FAILING_SQLITE: &str = "INSERT INTO \"shared_notes\" (\"no_such_column\") VALUES ('x')";

/// A statement that fails in the replay tests on a table no ladder creates. A
/// replay that drops `shared_notes` earlier in the same level would make
/// `FAILING_SQLITE` fail with "no such table" rather than on its column, so the
/// replay failure uses this statement, whose failure does not depend on the drop.
pub(super) const REPLAY_FAILING_SQLITE: &str = "INSERT INTO \"replay_missing_table\" (\"id\") VALUES ('x')";

/// The id of the row that a drop-and-recreate hop seeds with raw SQL. A fixed
/// value, so each read names the row it expects.
pub(super) fn seeded_id() -> Uuid {
    Uuid::from_u128(0x5eed_0000_0000_0000_0000_0000_0000_0001)
}

/// Raw DDL that seeds the row `seeded_id` into `shared_notes`. It runs after the
/// table exists, in the same hop, so the seed does not depend on the registry.
pub(super) fn seed_sqlite() -> String {
    format!(
        "INSERT INTO \"shared_notes\" (\"id\", \"note\") VALUES ('{}', 'seeded by a hop')",
        seeded_id()
    )
}

/// The error that rolls back an enclosing bracket in the replay tests.
pub(super) fn deliberate_rollback() -> StorageError {
    StorageError::BackendError {
        underlying: "deliberate rollback in a replay test".to_string(),
    }
}

/// Insert the seeded row through the owning kit's registered declaration. Used
/// only while the owner is registered, before any other kit runs.
pub(super) fn insert_seeded_row_as_owner(storage: &dyn Storage) {
    storage
        .row_store()
        .insert(
            TABLE,
            BTreeMap::from([
                ("id".to_string(), TypedValue::Uuid(seeded_id())),
                ("note".to_string(), TypedValue::Text("inserted by the owner".to_string())),
            ]),
        )
        .expect("the owner inserts a shared_notes row while it is registered");
}

/// The whole-row read of `shared_notes` returns the seeded row, and its `id`
/// decodes as a uuid. A table with no registered declaration reads its uuid
/// column as text, so a decode as uuid means the declaration is still
/// registered.
pub(super) fn assert_seeded_row_reads_typed(storage: &dyn Storage) {
    let rows = storage
        .row_store()
        .query(TABLE, None, &[], None, None)
        .expect("query shared_notes");
    assert_eq!(rows.len(), 1, "shared_notes holds the seeded row");
    assert_eq!(
        rows[0].values.get("id"),
        Some(&TypedValue::Uuid(seeded_id())),
        "shared_notes.id decodes as a uuid, so its declaration is still registered"
    );
}

/// `table` is not physically present, so a read of it fails.
pub(super) fn assert_table_absent(storage: &dyn Storage, table: &str) {
    assert!(
        storage.row_store().query(table, None, &[], None, None).is_err(),
        "{table} must not exist after the owner dropped it"
    );
}
