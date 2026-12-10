//! S-23: a SQLite rename moves table ownership with the ledger row, and a rollback undoes it.

use persistence_kit::{IsolationLevel, SchemaKitRenameOutcome, Storage, TypedValue};
use uuid::Uuid;
use crate::common;
use common::uncached_sqlite_storage;

use super::support_layouts::*;
use super::support_renames::*;

// ─────────────────────────────────────────────────────────────────
// S-23 (K-498): a SQLite rename moves table ownership with the ledger row
// ─────────────────────────────────────────────────────────────────

/// S-23 (a). A rename moves the table ownership of `OldKit` to `NewKit`. The
/// migrate under `NewKit` therefore owns `drawers` and replaces its declaration,
/// so the added `payload_id` reads back as a uuid, through `query` and through the
/// inventory snapshot.
#[test]
fn sqlite_rename_moves_table_ownership_so_migrate_under_new_id_replaces_declaration() {
    let storage = uncached_sqlite_storage!();
    storage.open(&layout_v1("OldKit")).expect("open OldKit v1");
    let outcome = storage
        .rename_schema_kit("OldKit", "NewKit")
        .expect("rename OldKit to NewKit");
    assert_eq!(outcome, SchemaKitRenameOutcome::Renamed { version: 1 });
    storage
        .migrate(&layout_v2("NewKit"))
        .expect("migrate NewKit to v2: add payload_id");

    let payload = Uuid::new_v4();
    let (queried, snapshotted) = insert_and_read_payload(&*storage, payload);
    assert_eq!(
        (queried, snapshotted),
        (Some(TypedValue::Uuid(payload)), Some(TypedValue::Uuid(payload))),
        "after the rename NewKit owns drawers, so its migrate must replace the declaration: \
         payload_id must read as Uuid through query and the inventory snapshot"
    );
}

/// S-23 (a2). Inside one transaction the rename moves ownership before the
/// migrate under `NewKit` runs, so that migrate replaces the declaration. The
/// new shape must still hold after the commit.
#[test]
fn sqlite_rename_inside_transaction_moves_ownership_before_commit() {
    let storage = uncached_sqlite_storage!();
    storage.open(&layout_v1("OldKit")).expect("open OldKit v1");
    let mut renamed = None;
    storage
        .transaction(IsolationLevel::Serializable, &mut |_| {
            renamed = Some(storage.rename_schema_kit("OldKit", "NewKit")?);
            storage.migrate(&layout_v2("NewKit"))
        })
        .expect("the rename and the migrate commit together");
    assert_eq!(renamed, Some(SchemaKitRenameOutcome::Renamed { version: 1 }));

    let payload = Uuid::new_v4();
    let (queried, snapshotted) = insert_and_read_payload(&*storage, payload);
    assert_eq!(
        (queried, snapshotted),
        (Some(TypedValue::Uuid(payload)), Some(TypedValue::Uuid(payload))),
        "after the commit NewKit owns drawers: payload_id must read as Uuid through query \
         and the inventory snapshot"
    );
}

/// S-23 (b). A rename inside a level that rolls back leaves the ownership with
/// `OldKit`. So the migrate under `NewKit` does not replace the declaration, and
/// the migrate under `OldKit` does. Each check runs on its own storage.
///
/// Guards the outer rollback's ownership undo: a ledger-only rollback must not
/// leave the target kit owning the registered declaration.
#[test]
fn sqlite_rolled_back_rename_leaves_table_ownership_with_old_id() {
    let payload = Uuid::new_v4();

    let new_id = storage_after_rolled_back_rename();
    new_id
        .migrate(&layout_v2("NewKit"))
        .expect("migrate NewKit to v2");
    let (queried, snapshotted) = insert_and_read_payload(&*new_id, payload);
    assert_ne!(
        queried,
        Some(TypedValue::Uuid(payload)),
        "NewKit must not own drawers after the rollback, so its migrate must not replace \
         the declaration (queried payload_id: {queried:?})"
    );
    assert_ne!(
        snapshotted,
        Some(TypedValue::Uuid(payload)),
        "NewKit must not own drawers after the rollback, so its migrate must not replace \
         the declaration (snapshot payload_id: {snapshotted:?})"
    );

    let old_id = storage_after_rolled_back_rename();
    old_id
        .migrate(&layout_v2("OldKit"))
        .expect("migrate OldKit to v2");
    let (queried, snapshotted) = insert_and_read_payload(&*old_id, payload);
    assert_eq!(
        (queried, snapshotted),
        (Some(TypedValue::Uuid(payload)), Some(TypedValue::Uuid(payload))),
        "OldKit still owns drawers after the rollback, so its migrate must replace the declaration"
    );
}

/// S-23 (b2). As `sqlite_rolled_back_rename_leaves_table_ownership_with_old_id`,
/// but the rename runs in an inner nested level, and the outer level commits.
///
/// Guards the savepoint rollback's ownership undo even when the parent commits.
#[test]
fn sqlite_rolled_back_inner_level_rename_leaves_table_ownership_with_old_id() {
    let payload = Uuid::new_v4();

    let new_id = storage_after_rolled_back_inner_level_rename();
    new_id
        .migrate(&layout_v2("NewKit"))
        .expect("migrate NewKit to v2");
    let (queried, snapshotted) = insert_and_read_payload(&*new_id, payload);
    assert_ne!(
        queried,
        Some(TypedValue::Uuid(payload)),
        "NewKit must not own drawers after the inner rollback, so its migrate must not replace \
         the declaration (queried payload_id: {queried:?})"
    );
    assert_ne!(
        snapshotted,
        Some(TypedValue::Uuid(payload)),
        "NewKit must not own drawers after the inner rollback, so its migrate must not replace \
         the declaration (snapshot payload_id: {snapshotted:?})"
    );

    let old_id = storage_after_rolled_back_inner_level_rename();
    old_id
        .migrate(&layout_v2("OldKit"))
        .expect("migrate OldKit to v2");
    let (queried, snapshotted) = insert_and_read_payload(&*old_id, payload);
    assert_eq!(
        (queried, snapshotted),
        (Some(TypedValue::Uuid(payload)), Some(TypedValue::Uuid(payload))),
        "OldKit still owns drawers after the inner rollback, so its migrate must replace the declaration"
    );
}

/// S-23 (c). A rename that moves no ledger row moves no ownership. NoRow has no
/// source row. Conflict has rows under both ids. In each case the migrate under
/// the target id leaves the declaration alone, and the owner keeps it.
///
/// Guards the ordering: ownership moves only after a successful ledger update.
#[test]
fn sqlite_no_row_and_conflict_renames_move_no_table_ownership() {
    let payload = Uuid::new_v4();

    // NoRow: the target id's migrate must not replace the declaration.
    let no_row_target = storage_after_no_row_rename();
    no_row_target
        .migrate(&layout_v2("NewKit"))
        .expect("migrate NewKit to v2");
    let (queried, snapshotted) = insert_and_read_payload(&*no_row_target, payload);
    assert_ne!(
        queried,
        Some(TypedValue::Uuid(payload)),
        "NoRow rename: NewKit must not own drawers (queried payload_id: {queried:?})"
    );
    assert_ne!(
        snapshotted,
        Some(TypedValue::Uuid(payload)),
        "NoRow rename: NewKit must not own drawers (snapshot payload_id: {snapshotted:?})"
    );

    // NoRow control: the owner keeps the tables.
    let no_row_owner = storage_after_no_row_rename();
    no_row_owner
        .migrate(&layout_v2("OldKit"))
        .expect("migrate OldKit to v2");
    let (queried, snapshotted) = insert_and_read_payload(&*no_row_owner, payload);
    assert_eq!(
        (queried, snapshotted),
        (Some(TypedValue::Uuid(payload)), Some(TypedValue::Uuid(payload))),
        "NoRow rename: OldKit must still own drawers"
    );

    // Conflict: the target id's migrate must not replace the declaration.
    let conflict_target = storage_after_conflict_rename();
    conflict_target
        .migrate(&layout_v2("NewKit"))
        .expect("migrate NewKit to v2");
    let (queried, snapshotted) = insert_and_read_payload(&*conflict_target, payload);
    assert_ne!(
        queried,
        Some(TypedValue::Uuid(payload)),
        "Conflict rename: NewKit must not own drawers (queried payload_id: {queried:?})"
    );
    assert_ne!(
        snapshotted,
        Some(TypedValue::Uuid(payload)),
        "Conflict rename: NewKit must not own drawers (snapshot payload_id: {snapshotted:?})"
    );

    // Conflict control: the owner keeps the tables.
    let conflict_owner = storage_after_conflict_rename();
    conflict_owner
        .migrate(&layout_v2("OldKit"))
        .expect("migrate OldKit to v2");
    let (queried, snapshotted) = insert_and_read_payload(&*conflict_owner, payload);
    assert_eq!(
        (queried, snapshotted),
        (Some(TypedValue::Uuid(payload)), Some(TypedValue::Uuid(payload))),
        "Conflict rename: OldKit must still own drawers"
    );
}
