//! The update carries the row on SQLite for keyless row-id tables and nil-value cases.

use crate::common::uncached_sqlite_storage;
use persistence_kit::{
    ColumnDeclaration, Migration, SchemaDeclaration, SchemaOperation, Storage, StorageEvent,
    TableDeclaration, TypedValue,
};
use std::collections::{BTreeMap, HashSet};
use uuid::Uuid;

use super::support::*;
use super::support_tables::*;

#[test]
fn sqlite_keyless_row_id_update_carries_full_row() {
    let scratched = uncached_sqlite_storage!();
    let storage: &dyn Storage = &*scratched;
    open_with(storage, vec![keyless_table()]);
    let row_id = Uuid::new_v4();
    storage.row_store().insert(KEYLESS, keyless_row(row_id, "a", "x")).expect("seed the row");
    let rx = observe(storage, KEYLESS);
    let by_name = eq(KEYLESS, "name", text("a"));
    storage.row_store().update(KEYLESS, set_v("y"), &by_name).expect("update the row");

    let changes = changes_after(&rx, 1);
    assert_eq!(changes.len(), 1, "one change, got {changes:?}");
    assert_eq!(changes[0].row_key, Some(row_id), "the change is keyed by row_id");
    let row = read_one(storage, KEYLESS, &by_name);
    assert_eq!(changes[0].values.as_ref(), Some(&row), "the change carries the full row");
}

/// Two keyless rows that agree on `row_id` and every unwritten column: both
/// changes carry the same post-update row.
#[test]
fn sqlite_shared_row_id_rows_carry_the_same_post_update_row() {
    let scratched = uncached_sqlite_storage!();
    let storage: &dyn Storage = &*scratched;
    open_with(storage, vec![keyless_table()]);
    let row_id = Uuid::new_v4();
    for _ in 0..2 {
        storage.row_store().insert(KEYLESS, keyless_row(row_id, "a", "x")).expect("seed a row");
    }
    let rx = observe(storage, KEYLESS);
    let count = storage
        .row_store()
        .update(KEYLESS, set_v("y"), &eq(KEYLESS, "name", text("a")))
        .expect("update both rows");
    assert_eq!(count, 2, "the update matches both rows");

    let rows = read_all(storage, KEYLESS);
    assert_eq!(rows.len(), 2, "both rows remain");
    assert_eq!(rows[0], rows[1], "the two rows read back identical");
    let changes = changes_after(&rx, 2);
    assert_eq!(changes.len(), 2, "one change per row, got {changes:?}");
    for change in &changes {
        assert_eq!(change.row_key, Some(row_id), "each change is keyed by the shared row_id");
        assert_eq!(change.values.as_ref(), Some(&rows[0]), "each change carries the post-update row");
    }
}

/// SQLite resolves `SET "BODY"` to the physical column `body`; the change still
/// carries the post-update row under the physical spelling.
#[test]
fn sqlite_differently_cased_set_name_carries_row() {
    let scratched = uncached_sqlite_storage!();
    let storage: &dyn Storage = &*scratched;
    open_with(storage, vec![notes_table()]);
    let id = Uuid::new_v4();
    storage.row_store().insert(NOTES, note(id, "g", "a", "old", 1)).expect("seed the row");
    let rx = observe(storage, NOTES);
    let by_id = eq(NOTES, "id", TypedValue::Uuid(id));
    let count = storage
        .row_store()
        .update(NOTES, BTreeMap::from([("BODY".to_string(), text("new"))]), &by_id)
        .expect("update through the upper-case name");
    assert_eq!(count, 1, "the update matches the one row");

    let row = read_one(storage, NOTES, &by_id);
    assert_eq!(row.get("body"), Some(&text("new")), "SQLite wrote the physical body column");
    let changes = changes_after(&rx, 1);
    assert_eq!(changes.len(), 1, "one change, got {changes:?}");
    assert_eq!(changes[0].row_key, Some(id), "the change names the row");
    assert_eq!(changes[0].values.as_ref(), Some(&row), "the change carries the post-update row");
}

/// SET writes non-UUID text into a declared UUID column, which SQLite stores. The
/// write has applied, so it succeeds; its change carries no values.
#[test]
fn sqlite_undecodable_written_value_carries_nil_values() {
    const REFS: &str = "refs";
    let scratched = uncached_sqlite_storage!();
    let storage: &dyn Storage = &*scratched;
    let table = TableDeclaration::new(
        REFS,
        vec![ColumnDeclaration::uuid("id"), ColumnDeclaration::uuid("ref_id")],
        vec!["id".to_string()],
    );
    open_with(storage, vec![table]);
    let id = Uuid::new_v4();
    let seed = BTreeMap::from([
        ("id".to_string(), TypedValue::Uuid(id)),
        ("ref_id".to_string(), TypedValue::Uuid(Uuid::new_v4())),
    ]);
    storage.row_store().insert(REFS, seed).expect("seed the row");
    let rx = observe(storage, REFS);
    let count = storage
        .row_store()
        .update(
            REFS,
            BTreeMap::from([("ref_id".to_string(), text("not-a-uuid"))]),
            &eq(REFS, "id", TypedValue::Uuid(id)),
        )
        .expect("the write applies and succeeds");
    assert_eq!(count, 1, "the update counts its row");

    let changes = changes_after(&rx, 1);
    assert_eq!(changes.len(), 1, "one change, got {changes:?}");
    assert_eq!(changes[0].row_key, Some(id), "the change names the row");
    assert_eq!(changes[0].values, None, "an undecodable post-update row carries no values");
}

/// A custom table whose `INTEGER PRIMARY KEY` aliases rowid, keyed by its `row_id`
/// column. `SET "rowid"` rewrites `id`, which pairing cannot see as written, so the
/// change keeps its row_id key and carries no values rather than a wrong row.
#[test]
fn sqlite_rowid_alias_write_carries_nil_values() {
    let scratched = uncached_sqlite_storage!();
    let storage: &dyn Storage = &*scratched;
    let creates_t = SchemaDeclaration::new(KIT, 1, vec![]).with_migrations(vec![Migration {
        from_version: 0,
        to_version: 1,
        operations: vec![SchemaOperation::Custom {
            sqlite: Some("CREATE TABLE t(id INTEGER PRIMARY KEY, row_id TEXT, v TEXT)".to_string()),
            postgresql: None,
        }],
    }]);
    storage.open(&creates_t).expect("the custom hop creates t");
    let row_id = Uuid::new_v4();
    storage
        .row_store()
        .insert("t", BTreeMap::from([("row_id".to_string(), text(&row_id.to_string())), ("v".to_string(), text("x"))]))
        .expect("seed the row");
    let rx = observe(storage, "t");
    let by_v = eq("t", "v", text("x"));
    let count = storage
        .row_store()
        .update("t", BTreeMap::from([("rowid".to_string(), TypedValue::Int(9))]), &by_v)
        .expect("SET rowid applies");
    assert_eq!(count, 1, "the update matches the one row");
    assert_eq!(read_one(storage, "t", &by_v).get("id"), Some(&TypedValue::Int(9)), "rowid wrote id");

    let changes = changes_after(&rx, 1);
    assert_eq!(changes.len(), 1, "one change, got {changes:?}");
    assert_eq!(changes[0].row_key, Some(row_id), "the change is keyed by row_id");
    assert_eq!(changes[0].values, None, "an uncertain pairing carries no values");
}

/// S-298 puts row-suppressing triggers outside the observer contract. This test
/// pins only that both ports still announce every pre-read row with `None`
/// values, as before RETURNING.
#[test]
fn sqlite_update_suppressed_by_trigger_still_emits_with_nil_values() {
    let scratched = uncached_sqlite_storage!();
    let storage: &dyn Storage = &*scratched;
    open_with(storage, vec![notes_table()]);
    let suppress = SchemaDeclaration::new(KIT, 2, vec![notes_table()]).with_migrations(vec![Migration {
        from_version: 1,
        to_version: 2,
        operations: vec![SchemaOperation::Custom {
            sqlite: Some(
                "CREATE TRIGGER notes_suppress BEFORE UPDATE ON notes BEGIN SELECT RAISE(IGNORE); END"
                    .to_string(),
            ),
            postgresql: None,
        }],
    }]);
    storage.migrate(&suppress).expect("the custom hop installs the trigger");
    let ids = [Uuid::new_v4(), Uuid::new_v4()];
    for (id, tag) in ids.iter().zip(["a", "b"]) {
        storage.row_store().insert(NOTES, note(*id, "g", tag, "old", 1)).expect("seed a row");
    }
    let rx = observe(storage, NOTES);
    let count = storage
        .row_store()
        .update(NOTES, set_body(text("new")), &eq(NOTES, "grp", text("g")))
        .expect("the suppressed update succeeds");
    assert_eq!(count, 0, "the trigger suppresses both rows");

    let changes = changes_after(&rx, 2);
    assert_eq!(changes.len(), 2, "one change per pre-read row, got {changes:?}");
    let mut keys = Vec::new();
    for change in &changes {
        assert_eq!(change.event, StorageEvent::Update, "each change is an update");
        assert_eq!(change.values, None, "a suppressed row carries no values");
        assert_eq!(
            change.changed_columns,
            Some(HashSet::from(["body".to_string()])),
            "changed_columns is the SET column"
        );
        keys.push(change.row_key.expect("an update names its row"));
    }
    keys.sort();
    let mut expected = ids.to_vec();
    expected.sort();
    assert_eq!(keys, expected, "the changes are keyed by the two rows");
}
