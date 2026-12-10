//! `open` with a newer declaration and SQLite `replay_ladder`: the warm row is evicted and the declared layout refreshed.

use super::*;

// ─────────────────────────────────────────────────────────────────
// open: a newer declaration's ladder evicts the warm row
// ─────────────────────────────────────────────────────────────────

/// SQLite. Opening the same storage at v2 runs the 1 -> 2 DropColumn hop through
/// the open-time migration, while the row is warm.
#[test]
fn open_schema_migration_evicts_cached_row_sqlite() {
    let dir = ScratchDir::new("pk_open_evict");
    let storage = SqliteStorage::new(sqlite_config(&dir)).expect("open sqlite storage");
    let id = Uuid::new_v4();
    let (rows, _hot) = open_seed_warm(&storage, id);

    storage
        .open(&items_v2())
        .expect("open at v2 runs the 1 -> 2 DropColumn hop");

    assert_note_gone(&*rows, id, "sqlite open-time migration");
}

/// InMemory twin of `open_schema_migration_evicts_cached_row_sqlite`.
#[test]
fn open_schema_migration_evicts_cached_row_inmemory() {
    let storage = InMemoryStorage::new(inmemory_config());
    let id = Uuid::new_v4();
    let (rows, _hot) = open_seed_warm(&storage, id);

    storage
        .open(&items_v2())
        .expect("open at v2 runs the 1 -> 2 DropColumn hop");

    assert_note_gone(&*rows, id, "inmemory open-time migration");
}

// ─────────────────────────────────────────────────────────────────
// replay_ladder: the repair entry point evicts the warm row (SQLite)
// ─────────────────────────────────────────────────────────────────

/// SQLite. `replay_ladder` from version 1 reruns the 1 -> 2 DropColumn without
/// touching the ledger. The warm row must still be evicted.
#[test]
fn replay_ladder_evicts_cached_row_sqlite() {
    let dir = ScratchDir::new("pk_replay_evict");
    let storage = SqliteStorage::new(sqlite_config(&dir)).expect("open sqlite storage");
    let id = Uuid::new_v4();
    let (rows, _hot) = open_seed_warm(&storage, id);

    storage
        .replay_ladder(&items_v2(), 1)
        .expect("replay the 1 -> 2 DropColumn hop");
    assert!(
        !sqlite_items_has_note(&estate_path(&dir)),
        "precondition: the replayed DropColumn ran"
    );

    assert_note_gone(&*rows, id, "sqlite replay_ladder");
}

// ─────────────────────────────────────────────────────────────────
// replay_ladder: a replayed hop refreshes the declared layout (SQLite)
// ─────────────────────────────────────────────────────────────────

/// SQLite. `replay_ladder` from version 1 runs the 1 -> 2 DropColumn hops that
/// `migrate` runs on `drawers` and `nodes`. The inventory snapshot must select
/// exactly the columns the replayed shape has, without the dropped `legacy`.
#[test]
fn replay_ladder_drop_column_refreshes_inventory_snapshot_shape_sqlite() {
    let dir = ScratchDir::new("pk_replay_inventory_shape");
    let storage = SqliteStorage::new(sqlite_config(&dir)).expect("open sqlite storage");
    assert_inventory_snapshot_after_drop_column(&storage, |v2| {
        storage
            .replay_ladder(v2, 1)
            .expect("replay the 1 -> 2 DropColumn hops from version 1");
        assert!(
            ["drawers", "nodes"]
                .into_iter()
                .all(|table| !sqlite_table_has_column(&estate_path(&dir), table, "legacy")),
            "precondition: the replayed DropColumn removed legacy from drawers and nodes"
        );
    });
}

/// SQLite. `replay_ladder` from version 1 runs the 1 -> 2 AddColumn hop that
/// `migrate` runs, adding a nullable uuid `payload_id` to `drawers`. Uncached, as
/// the migrate twin is. The added column must read back as `Uuid` through `query`
/// and appear as `Uuid` in the inventory snapshot. Both `drawers` and `nodes` are
/// declared because the inventory snapshot reads both.
#[test]
fn replay_ladder_add_column_refreshes_typed_table_declaration_sqlite() {
    let dir = ScratchDir::new("pk_replay_typed_decl_refresh");
    let mut config = sqlite_config(&dir);
    config.cache_config = EstateCacheConfig::disabled();
    let storage = SqliteStorage::new(config).expect("open uncached sqlite storage");
    let v1 = SchemaDeclaration::new(
        "TypedMigrationKit",
        1,
        vec![
            TableDeclaration::new(
                "drawers",
                vec![ColumnDeclaration::uuid("id")],
                vec!["id".to_string()],
            ),
            TableDeclaration::new(
                "nodes",
                vec![ColumnDeclaration::uuid("id")],
                vec!["id".to_string()],
            ),
        ],
    );
    let payload_column = ColumnDeclaration::uuid("payload_id").nullable();
    let v2 = SchemaDeclaration::new(
        "TypedMigrationKit",
        2,
        vec![
            TableDeclaration::new(
                "drawers",
                vec![ColumnDeclaration::uuid("id"), payload_column.clone()],
                vec!["id".to_string()],
            ),
            TableDeclaration::new(
                "nodes",
                vec![ColumnDeclaration::uuid("id")],
                vec!["id".to_string()],
            ),
        ],
    )
    .with_migrations(vec![Migration {
        from_version: 1,
        to_version: 2,
        operations: vec![SchemaOperation::AddColumn {
            table: "drawers".to_string(),
            column: payload_column,
        }],
    }]);

    storage.open(&v1).expect("open v1");
    storage
        .replay_ladder(&v2, 1)
        .expect("replay the 1 -> 2 AddColumn hop from version 1");
    assert!(
        sqlite_table_has_column(&estate_path(&dir), "drawers", "payload_id"),
        "precondition: the replayed AddColumn added drawers.payload_id"
    );
    let rows = storage.row_store();
    let row_id = Uuid::new_v4();
    let payload_id = Uuid::new_v4();
    rows.insert(
        "drawers",
        BTreeMap::from([
            ("id".to_string(), TypedValue::Uuid(row_id)),
            ("payload_id".to_string(), TypedValue::Uuid(payload_id)),
        ]),
    )
    .expect("insert drawer row with payload_id");

    let found = rows
        .query("drawers", None, &[], None, None)
        .expect("query drawers");
    assert_eq!(found.len(), 1, "drawers: the inserted row is present");
    let queried = found[0].values.get("payload_id").cloned();

    let snapshot = storage
        .capture_inventory_snapshot(InventorySnapshotLimits::production())
        .expect("capture inventory after replayed ADD COLUMN");
    assert_eq!(snapshot.drawers.len(), 1, "inventory: the drawer row is present");
    let snapshotted = snapshot.drawers[0].values.get("payload_id").cloned();

    // One assertion over both reads, so a failure reports both values at once.
    // Left: payload_id as query decodes it, then as the snapshot carries it.
    assert_eq!(
        (queried, snapshotted),
        (Some(TypedValue::Uuid(payload_id)), Some(TypedValue::Uuid(payload_id))),
        "replayed payload_id must decode as Uuid through query and appear as Uuid in the inventory snapshot"
    );
}
