//! S-50: migrate declarations follow the transaction and savepoint lifetime on SQLite.

use persistence_kit::{
    ColumnDeclaration, IndexDeclaration, InventorySnapshotLimits, IsolationLevel, Migration,
    SchemaDeclaration, SchemaKitRenameOutcome, SchemaOperation, Storage, TableDeclaration,
    TypedValue,
};
use std::collections::BTreeMap;
use uuid::Uuid;
use crate::common;
use common::uncached_sqlite_storage;

use super::support_layouts::*;

// S-50: migrate declarations follow the transaction/savepoint lifetime.

/// A migrate inside a rolled-back transaction leaves the old declarations in
/// place. The ledger row returns to version 1 and the base layout is still the
/// registered one. The restored owner's later migrate then runs as if the
/// rolled-back one never happened: it replaces the declaration, so `payload_id`
/// reads back as a uuid through query and the inventory snapshot (S-50). Rust
/// keeps another kit's same-name declaration rather than rejecting it, so the
/// test registers the matching base layout under `OtherKit` first.
#[test]
fn sqlite_rolled_back_migrate_leaves_old_declarations() {
    let storage = uncached_sqlite_storage!();
    storage.open(&layout_v1("OldKit")).expect("open base");
    let outcome = storage.transaction(IsolationLevel::Serializable, &mut |_| {
        storage.migrate(&layout_v2("OldKit")).expect("migration succeeds before deliberate rollback");
        Err(deliberate_rollback())
    });
    assert!(outcome.is_err());
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 1);
    assert_base_declarations(&*storage);

    // Rust preserves a different kit's same-name declaration instead of
    // rejecting it; the restored owner must still be able to replace it.
    storage.migrate(&layout_v1("OtherKit")).expect("register matching base layout");
    storage.row_store().delete("drawers", &persistence_kit::StoragePredicate::IsTrue)
        .expect("remove base drawer");
    storage.migrate(&layout_v2("OldKit")).expect("owner migrates after rollback");
    let payload = Uuid::new_v4();
    assert_eq!(insert_and_read_payload(&*storage, payload),
        (Some(TypedValue::Uuid(payload)), Some(TypedValue::Uuid(payload))));
}

/// A rename, a migrate under the new id and a rollback of the whole block leave
/// the old layout under the old id. The rename's ownership move is undone (S-23),
/// and the declaration the migrate replaced is put back (S-50). NewKit is then
/// not the owner: its later migrate does not replace `drawers`, so `payload_id`
/// does not read back as a uuid through query or the inventory snapshot.
#[test]
fn sqlite_rename_then_migrate_under_new_id_then_rollback_leaves_old_layout_under_old_id() {
    let storage = uncached_sqlite_storage!();
    storage.open(&layout_v1("OldKit")).expect("open base");
    let outcome = storage.transaction(IsolationLevel::Serializable, &mut |_| {
        assert_eq!(storage.rename_schema_kit("OldKit", "NewKit")?,
            SchemaKitRenameOutcome::Renamed { version: 1 });
        storage.migrate(&layout_v2("NewKit")).expect("new owner migration succeeds before rollback");
        Err(deliberate_rollback())
    });
    assert!(outcome.is_err());
    assert_ledger_rolled_back(&*storage);
    assert_base_declarations(&*storage);
    storage.row_store().delete("drawers", &persistence_kit::StoragePredicate::IsTrue)
        .expect("remove base drawer");
    storage.migrate(&layout_v2("NewKit")).expect("non-owner migration");
    let payload = Uuid::new_v4();
    let (queried, snapshotted) = insert_and_read_payload(&*storage, payload);
    assert_ne!(queried, Some(TypedValue::Uuid(payload)), "NewKit must not own drawers");
    assert_ne!(snapshotted, Some(TypedValue::Uuid(payload)), "NewKit must not own drawers");
}

/// Rust only. A rolled-back nested transaction restores only the declarations its
/// own migrate registered, replaced or pruned. The outer level's migrate is
/// committed by the outer COMMIT and keeps its declarations: the inner rollback
/// discards `inner_id`, while the outer `payload_id` column survives both the
/// query and the inventory snapshot.
#[test]
fn sqlite_rolled_back_inner_level_migrate_restores_only_inner_declarations() {
    let storage = uncached_sqlite_storage!();
    storage.open(&layout_v1("OldKit")).expect("open base");
    let inner_column = ColumnDeclaration::uuid("inner_id").nullable();
    let mut inner_layout = layout_v2("OldKit");
    inner_layout.version = 3;
    inner_layout.tables[0].columns.push(inner_column.clone());
    inner_layout.migrations.push(Migration {
        from_version: 2, to_version: 3,
        operations: vec![SchemaOperation::AddColumn { table: "drawers".into(), column: inner_column }],
    });
    storage.transaction(IsolationLevel::Serializable, &mut |_| {
        storage.migrate(&layout_v2("OldKit"))?;
        let inner = storage.transaction(IsolationLevel::Serializable, &mut |_| {
            storage.migrate(&inner_layout).expect("inner migration succeeds before rollback");
            Err(deliberate_rollback())
        });
        assert!(inner.is_err());
        Ok(())
    }).expect("outer migration commits");
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 2);
    let payload = Uuid::new_v4();
    storage.row_store().insert("drawers", BTreeMap::from([
        ("id".into(), TypedValue::Uuid(Uuid::new_v4())),
        ("payload_id".into(), TypedValue::Uuid(payload)),
    ])).expect("outer column survives");
    let rows = storage.row_store().query("drawers", None, &[], None, None).unwrap();
    assert_eq!(rows[0].values.get("payload_id"), Some(&TypedValue::Uuid(payload)));
    let snapshot = storage.capture_inventory_snapshot(InventorySnapshotLimits::production());
    assert!(snapshot.is_ok(), "inner rollback must discard inner_id while retaining outer payload_id: {snapshot:?}");
    let snapshot = snapshot.unwrap();
    assert_eq!(snapshot.drawers[0].values.get("payload_id"), Some(&TypedValue::Uuid(payload)));
    assert!(!snapshot.drawers[0].values.contains_key("inner_id"));
}

/// A migrate in a committed transaction keeps its declarations. The ledger
/// reaches version 2. A different kit's migrate with the base layout does not
/// replace the committed owner's declaration: Rust ignores it, so `payload_id`
/// still reads back as a uuid through query and the inventory snapshot.
#[test]
fn sqlite_committed_migrate_keeps_new_declarations() {
    let storage = uncached_sqlite_storage!();
    storage.open(&layout_v1("OldKit")).expect("open base");
    storage.transaction(IsolationLevel::Serializable, &mut |_| storage.migrate(&layout_v2("OldKit")))
        .expect("commit migration");
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 2);
    // A different kit cannot replace the committed owner's declaration.
    storage.migrate(&layout_v1("OtherKit")).expect("Rust ignores other kit's declaration");
    let payload = Uuid::new_v4();
    assert_eq!(insert_and_read_payload(&*storage, payload),
        (Some(TypedValue::Uuid(payload)), Some(TypedValue::Uuid(payload))));
}

/// A rolled-back migrate that adds a table, with an index on it, leaves the table
/// unregistered: a different kit may then declare `extra` with its own layout,
/// and that declaration is the one the typed read uses (S-50).
#[test]
fn sqlite_rolled_back_migrate_that_adds_a_table_leaves_it_unregistered() {
    let storage = uncached_sqlite_storage!();
    storage.open(&layout_v1("OldKit")).expect("open base");
    let added = TableDeclaration::new("extra", vec![
        ColumnDeclaration::uuid("id"), ColumnDeclaration::text("payload_id"),
    ], vec!["id".into()]);
    let mut tables = base_tables();
    tables.push(added);
    let added_layout = SchemaDeclaration::new("OldKit", 2, tables)
        .with_indices(vec![IndexDeclaration::new("extra_payload", "extra", vec!["payload_id".into()])]);
    let outcome = storage.transaction(IsolationLevel::Serializable, &mut |_| {
        storage.migrate(&added_layout).expect("added table migration succeeds before rollback");
        Err(deliberate_rollback())
    });
    assert!(outcome.is_err());
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 1);
    let other_layout = SchemaDeclaration::new("OtherKit", 1, vec![TableDeclaration::new(
        "extra", vec![ColumnDeclaration::uuid("id"), ColumnDeclaration::uuid("payload_id")], vec!["id".into()],
    )]);
    storage.migrate(&other_layout).expect("other kit registers extra after rollback");
    assert_eq!(storage.current_schema_version_for("OtherKit").unwrap(), 1);
    let payload = Uuid::new_v4();
    storage.row_store().insert("extra", BTreeMap::from([
        ("id".into(), TypedValue::Uuid(Uuid::new_v4())),
        ("payload_id".into(), TypedValue::Uuid(payload)),
    ])).expect("insert extra under new declaration");
    let rows = storage.row_store().query("extra", None, &[], None, None).unwrap();
    assert_eq!(rows[0].values.get("payload_id"), Some(&TypedValue::Uuid(payload)),
        "rolled-back extra must be unregistered so OtherKit's UUID declaration wins, not OldKit's text declaration");
}
