//! `rename_schema_kit` moves the ledger row on SQLite and InMemory, and a second call is a no-op.

use persistence_kit::inmemory::InMemoryStorage;
use persistence_kit::{SchemaDeclaration, SchemaKitRenameOutcome, Storage};
use uuid::Uuid;

use super::support::*;

#[test]
fn sqlite_row_moves_with_its_version_and_second_call_is_no_op() {
    let storage = sqlite_storage();
    storage.open(&ladder("OldKit")).expect("open");
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 3);
    assert_eq!(probe_rows(&*storage), 1);

    let first = storage.rename_schema_kit("OldKit", "NewKit").expect("rename");
    assert_eq!(first, SchemaKitRenameOutcome::Renamed { version: 3 });
    assert_eq!(storage.current_schema_version_for("NewKit").unwrap(), 3);
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 0);

    let second = storage.rename_schema_kit("OldKit", "NewKit").expect("rename again");
    assert_eq!(second, SchemaKitRenameOutcome::NoRow);
    assert_eq!(storage.current_schema_version_for("NewKit").unwrap(), 3);
}

#[test]
fn sqlite_store_opened_under_the_new_id_does_not_replay_its_ladder() {
    let storage = sqlite_storage();
    storage.open(&ladder("OldKit")).expect("open");
    assert_eq!(probe_rows(&*storage), 1);
    storage.rename_schema_kit("OldKit", "NewKit").expect("rename");

    // The renamed store finds its row and runs nothing.
    storage.open(&ladder("NewKit")).expect("open under new id");
    assert_eq!(probe_rows(&*storage), 1);
    assert_eq!(storage.current_schema_version_for("NewKit").unwrap(), 3);

    // Control: an id with no row replays from version 0.
    storage.open(&ladder("UnrenamedKit")).expect("open under a third id");
    assert_eq!(probe_rows(&*storage), 2);
}

#[test]
fn sqlite_both_ids_present_is_a_conflict_that_changes_nothing() {
    let storage = sqlite_storage();
    storage.open(&SchemaDeclaration::new("OldKit", 1, vec![])).expect("open old");
    storage.open(&SchemaDeclaration::new("NewKit", 2, vec![])).expect("open new");

    let outcome = storage.rename_schema_kit("OldKit", "NewKit").expect("rename");
    assert_eq!(
        outcome,
        SchemaKitRenameOutcome::Conflict { old_version: 1, new_version: 2 }
    );
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 1);
    assert_eq!(storage.current_schema_version_for("NewKit").unwrap(), 2);
}

#[test]
fn sqlite_other_rows_are_untouched() {
    let storage = sqlite_storage();
    storage.open(&SchemaDeclaration::new("OldKit", 4, vec![])).expect("open old");
    storage.open(&SchemaDeclaration::new("Bystander", 7, vec![])).expect("open bystander");
    storage.rename_schema_kit("OldKit", "NewKit").expect("rename");
    assert_eq!(storage.current_schema_version_for("Bystander").unwrap(), 7);
    assert_eq!(storage.current_schema_version_for("NewKit").unwrap(), 4);
}

#[test]
fn inmemory_entry_moves_with_its_version_and_second_call_is_no_op() {
    let storage = InMemoryStorage::with_estate(Uuid::new_v4());
    storage.open(&SchemaDeclaration::new("OldKit", 3, vec![])).expect("open");

    let first = storage.rename_schema_kit("OldKit", "NewKit").expect("rename");
    assert_eq!(first, SchemaKitRenameOutcome::Renamed { version: 3 });
    assert_eq!(storage.current_schema_version_for("NewKit").unwrap(), 3);
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 0);

    let second = storage.rename_schema_kit("OldKit", "NewKit").expect("rename again");
    assert_eq!(second, SchemaKitRenameOutcome::NoRow);
    assert_eq!(storage.current_schema_version_for("NewKit").unwrap(), 3);
}

#[test]
fn inmemory_both_ids_present_is_a_conflict_that_changes_nothing() {
    let storage = InMemoryStorage::with_estate(Uuid::new_v4());
    storage.open(&SchemaDeclaration::new("OldKit", 1, vec![])).expect("open old");
    storage.open(&SchemaDeclaration::new("NewKit", 2, vec![])).expect("open new");

    let outcome = storage.rename_schema_kit("OldKit", "NewKit").expect("rename");
    assert_eq!(
        outcome,
        SchemaKitRenameOutcome::Conflict { old_version: 1, new_version: 2 }
    );
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 1);
    assert_eq!(storage.current_schema_version_for("NewKit").unwrap(), 2);
}

#[test]
fn inmemory_other_entries_and_the_global_maximum_are_untouched() {
    let storage = InMemoryStorage::with_estate(Uuid::new_v4());
    storage.open(&SchemaDeclaration::new("OldKit", 4, vec![])).expect("open old");
    storage.open(&SchemaDeclaration::new("Bystander", 7, vec![])).expect("open bystander");
    storage.rename_schema_kit("OldKit", "NewKit").expect("rename");
    assert_eq!(storage.current_schema_version_for("Bystander").unwrap(), 7);
    assert_eq!(storage.current_schema_version_for("NewKit").unwrap(), 4);
    assert_eq!(storage.current_schema_version().unwrap(), 7);
}
