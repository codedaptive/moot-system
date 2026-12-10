//! Shape assertions: the row after a dropped column, the SQLite file's columns, and the inventory snapshot across a drop.

use super::*;

/// The row has exactly the surviving columns, with neither stale nor phantom keys.
pub(super) fn assert_exact_shape(after: &StorageRow, id: Uuid, what: &str) {
    assert_eq!(
        after.values.keys().map(String::as_str).collect::<BTreeSet<_>>(),
        BTreeSet::from(["id", "val"]),
        "{what}: the read must have exactly the migrated table's columns"
    );
    assert_eq!(
        after.values.get("id"),
        Some(&TypedValue::Uuid(id)),
        "{what}: the surviving id column still reads"
    );
    assert_eq!(
        after.values.get("val"),
        Some(&TypedValue::Text("kept".to_string())),
        "{what}: the surviving val column still reads"
    );
}

/// The row after a schema change that dropped `note` has exactly the new shape.
pub(super) fn assert_note_gone(rows: &dyn RowStore, id: Uuid, what: &str) {
    assert_exact_shape(&read_row(rows, id), id, what);
}

/// Whether the SQLite file at `path` has column `column` on `table`, read through
/// a second connection so the storage's cache and declaration play no part.
pub(super) fn sqlite_table_has_column(path: &str, table: &str, column: &str) -> bool {
    let conn = crate::sqlite_open_v2(path, rusqlite::OpenFlags::default())
        .expect("SQLite initialization must succeed").expect("open the estate file");
    let count: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM pragma_table_info(?1) WHERE name = ?2",
            [table, column],
            |row| row.get(0),
        )
        .expect("read table columns");
    count == 1
}

/// Whether the SQLite file at `path` still has `items.note`.
pub(super) fn sqlite_items_has_note(path: &str) -> bool {
    sqlite_table_has_column(path, "items", "note")
}

/// Opens `storage` at v1, where `drawers` and `nodes` each declare `legacy`, seeds
/// one row per table, and checks the inventory snapshot on both sides of the change.
/// `evolve` applies the v2 declaration, which drops `legacy` from both tables: a
/// `migrate` in the migrate twins, a `replay_ladder` in the replay test. After it,
/// the snapshot must select exactly the columns v2 declares.
pub(super) fn assert_inventory_snapshot_after_drop_column(
    storage: &dyn Storage,
    evolve: impl FnOnce(&SchemaDeclaration),
) {
    let tables = |with_legacy| ["drawers", "nodes"].into_iter().map(|table| {
        let mut columns = vec![ColumnDeclaration::uuid("id"), ColumnDeclaration::text("name")];
        if with_legacy {
            columns.push(ColumnDeclaration::text("legacy"));
        }
        TableDeclaration::new(table, columns, vec!["id".to_string()])
    }).collect();
    let v1 = SchemaDeclaration::new(KIT_ID, 1, tables(true));
    let v2 = SchemaDeclaration::new(KIT_ID, 2, tables(false)).with_migrations(vec![Migration {
        from_version: 1,
        to_version: 2,
        operations: ["drawers", "nodes"].into_iter().map(|table| SchemaOperation::DropColumn {
            table: table.to_string(),
            column_name: "legacy".to_string(),
        }).collect(),
    }]);
    storage.open(&v1).expect("open inventory schema with legacy columns");
    let rows = storage.row_store();
    let ids = [Uuid::new_v4(), Uuid::new_v4()];
    for (table, id) in ["drawers", "nodes"].into_iter().zip(ids) {
        rows.insert(table, BTreeMap::from([
            ("id".to_string(), TypedValue::Uuid(id)),
            ("name".to_string(), TypedValue::Text("kept".to_string())),
            ("legacy".to_string(), TypedValue::Text("old".to_string())),
        ])).expect("seed one inventory row per table");
    }
    let before = storage.capture_inventory_snapshot(InventorySnapshotLimits::production())
        .expect("capture inventory before DROP COLUMN");
    for (found, id) in [&before.drawers, &before.nodes].into_iter().zip(ids) {
        assert_eq!(found.len(), 1, "one inventory row before migration");
        assert_eq!(found[0].values, BTreeMap::from([
            ("id".to_string(), TypedValue::Uuid(id)),
            ("name".to_string(), TypedValue::Text("kept".to_string())),
            ("legacy".to_string(), TypedValue::Text("old".to_string())),
        ]), "inventory before migration has exactly id, name and legacy");
    }

    evolve(&v2);

    let after = storage.capture_inventory_snapshot(InventorySnapshotLimits::production())
        .expect("capture inventory after DROP COLUMN");
    for (found, id) in [&after.drawers, &after.nodes].into_iter().zip(ids) {
        assert_eq!(found.len(), 1, "one inventory row after migration");
        assert_eq!(found[0].values, BTreeMap::from([
            ("id".to_string(), TypedValue::Uuid(id)),
            ("name".to_string(), TypedValue::Text("kept".to_string())),
        ]), "inventory after the v2 change has exactly id and name");
    }
}
