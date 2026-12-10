//! `migrate` with a DROP COLUMN: the warm row is evicted, and uncached, projected and inventory reads see the new shape.

use super::*;

// ─────────────────────────────────────────────────────────────────
// migrate: a DROP COLUMN evicts the warm row
// ─────────────────────────────────────────────────────────────────

/// SQLite. The estate warms row `id` at v1. `migrate` to v2 drops `note`. The
/// read through the same row store must not carry the dropped column.
#[test]
fn migrate_drop_column_evicts_cached_row_sqlite() {
    let dir = ScratchDir::new("pk_migrate_evict_drop");
    let storage = SqliteStorage::new(sqlite_config(&dir)).expect("open sqlite storage");
    let id = Uuid::new_v4();
    let (rows, _hot) = open_seed_warm(&storage, id);

    storage
        .migrate(&items_v2())
        .expect("migrate v1 to v2: drop note");

    assert_note_gone(&*rows, id, "sqlite migrate");
}

/// Cached SELECT * statements must refresh metadata even without a row cache.
#[test]
fn uncached_read_after_drop_column_returns_new_shape_sqlite() {
    let dir = ScratchDir::new("pk_uncached_drop_shape");
    let (storage, rows, id) = open_uncached_seed(&dir);
    let predicate = id_predicate(id);
    let read = || rows.query("items", Some(&predicate), &[], None, None);
    let before = read().expect("prime prepared SELECT on the same connection");
    assert_eq!(before.len(), 1, "query: seeded row is present");
    assert_eq!(before[0].values, seed_row(id), "query: all three columns before migration");

    storage.migrate(&items_v2()).expect("drop note on the same connection");

    let after = read().expect("read after DROP COLUMN through the same uncached path");
    assert_eq!(after.len(), 1, "query: migrated row is present");
    assert_exact_shape(&after[0], id, "query");
}

/// An explicit projection keeps exactly its requested columns across migration.
#[test]
fn projected_read_after_drop_column_returns_new_shape_sqlite() {
    let dir = ScratchDir::new("pk_projected_drop_shape");
    let (storage, rows, id) = open_uncached_seed(&dir);
    let predicate = id_predicate(id);
    let read = || rows.query_projected(
        "items", &["id", "val"], Some(&predicate), &[], None, None,
    );
    let before = read().expect("prime prepared projected SELECT on the same connection");
    assert_eq!(before.len(), 1, "projected: seeded row is present");
    assert_exact_shape(&before[0], id, "projected before migration");

    storage.migrate(&items_v2()).expect("drop note on the same connection");

    let after = read().expect("read projected columns after DROP COLUMN");
    assert_eq!(after.len(), 1, "projected: migrated row is present");
    assert_exact_shape(&after[0], id, "projected after migration");
}

/// Nil and empty projections read the full row; a nonempty projection is exact.
#[test]
fn skip_corrupt_read_after_drop_column_returns_new_shape_sqlite() {
    let projections: [Option<&[&str]>; 3] = [None, Some(&[]), Some(&["id", "val"])];
    for columns in projections {
        let dir = ScratchDir::new("pk_skip_corrupt_drop_shape");
        let (storage, rows, id) = open_uncached_seed(&dir);
        let predicate = id_predicate(id);
        let read = || match columns {
            None => rows.query_skip_corrupt("items", Some(&predicate), &[], None, None),
            Some(columns) => rows.query_projected_skip_corrupt(
                "items", columns, Some(&predicate), &[], None, None,
            ),
        };
        let (before, skipped) = read().expect("prime prepared skip-corrupt SELECT");
        assert_eq!(skipped, 0, "columns={columns:?}: no corrupt rows before migration");
        assert_eq!(before.len(), 1, "columns={columns:?}: seeded row is present");
        if columns.is_none_or(|columns| columns.is_empty()) {
            assert_eq!(before[0].values, seed_row(id), "columns={columns:?}: full row before migration");
        } else {
            assert_exact_shape(&before[0], id, "skip-corrupt projection before migration");
        }

        storage.migrate(&items_v2()).expect("drop note on the same connection");

        let (after, skipped) = read().unwrap_or_else(|error| {
            panic!("columns={columns:?}: skip-corrupt read after DROP COLUMN: {error:?}")
        });
        assert_eq!(skipped, 0, "columns={columns:?}: no corrupt rows after migration");
        assert_eq!(after.len(), 1, "columns={columns:?}: migrated row is present");
        assert_exact_shape(&after[0], id, "skip-corrupt after migration");
    }
}

/// Dropping a middle column must not mislabel values in update/upsert preimages.
#[test]
fn uncached_preimages_after_drop_column_keep_changed_columns_sqlite() {
    for writer in ["update", "upsert"] {
        let dir = ScratchDir::new("pk_uncached_drop_preimage");
        let mut config = sqlite_config(&dir);
        config.cache_config = EstateCacheConfig::disabled();
        let storage = SqliteStorage::new(config).expect("open uncached sqlite storage");
        let v1 = SchemaDeclaration::new(
            KIT_ID,
            1,
            vec![TableDeclaration::new(
                "items",
                vec![
                    ColumnDeclaration::uuid("id"),
                    ColumnDeclaration::text("note").nullable(),
                    ColumnDeclaration::text("val"),
                ],
                vec!["id".to_string()],
            )],
        );
        storage.open(&v1).expect("open v1 with note between id and val");
        let rows = storage.row_store();
        let id = Uuid::new_v4();
        rows.insert("items", seed_row(id)).expect("seed row");
        let write = || match writer {
            "update" => rows
                .update(
                    "items",
                    BTreeMap::from([("val".to_string(), TypedValue::Text("kept".to_string()))]),
                    &id_predicate(id),
                )
                .map(|count| assert_eq!(count, 1, "the update matches the seeded row")),
            "upsert" => rows
                .upsert(
                    "items",
                    BTreeMap::from([
                        ("id".to_string(), TypedValue::Uuid(id)),
                        ("val".to_string(), TypedValue::Text("kept".to_string())),
                    ]),
                    &["id".to_string()],
                )
                .map(|_| ()),
            _ => unreachable!(),
        };
        write().expect("prime the preimage statement before DROP COLUMN");
        storage.migrate(&items_v2()).expect("drop the middle note column");
        let changes = storage.observer()
            .observe("items", BTreeSet::from([StorageEvent::Update]))
            .expect("observe post-migration write");

        write().expect("repeat the same no-op write after DROP COLUMN");

        let change = changes.try_recv().expect("the write emits its notification synchronously");
        assert_eq!(change.row_key, Some(id));
        let changed = change.changed_columns.expect("the preimage supplies changed columns");
        assert!(changed.is_empty(), "{writer}: no values changed, but stamped {changed:?}");
        assert_note_gone(&*rows, id, writer);
    }
}

/// Adding a nullable column must not make a no-op update or upsert look changed.
#[test]
fn unchanged_added_column_after_migration_has_no_changed_columns_sqlite() {
    for writer in ["update", "upsert"] {
        let dir = ScratchDir::new("pk_uncached_added_preimage");
        let mut config = sqlite_config(&dir);
        config.cache_config = EstateCacheConfig::disabled();
        let storage = SqliteStorage::new(config).expect("open uncached sqlite storage");
        assert!(storage.invalidator_probe().is_none(), "row caching is disabled");
        let mut table = TableDeclaration::new(
            "items",
            vec![ColumnDeclaration::uuid("id"), ColumnDeclaration::text("val").nullable()],
            vec!["id".to_string()],
        );
        let v2 = SchemaDeclaration::new(KIT_ID, 2, vec![table.clone()]);
        let added = ColumnDeclaration::text("added").nullable();
        table.columns.push(added.clone());
        let v3 = SchemaDeclaration::new(KIT_ID, 3, vec![table]).with_migrations(vec![Migration {
            from_version: 2,
            to_version: 3,
            operations: vec![SchemaOperation::AddColumn {
                table: "items".to_string(),
                column: added,
            }],
        }]);
        storage.open(&v2).expect("open two-column v2 schema");
        let rows = storage.row_store();
        let id = Uuid::new_v4();
        let seed = BTreeMap::from([
            ("id".to_string(), TypedValue::Uuid(id)),
            ("val".to_string(), TypedValue::Text("kept".to_string())),
        ]);
        rows.insert("items", seed).expect("seed two-column row");
        let write = |mut values: BTreeMap<String, TypedValue>| match writer {
            "update" => rows
                .update("items", values, &id_predicate(id))
                .map(|count| assert_eq!(count, 1, "the update matches the seeded row")),
            "upsert" => {
                values.insert("id".to_string(), TypedValue::Uuid(id));
                rows.upsert("items", values, &["id".to_string()]).map(|_| ())
            }
            _ => unreachable!(),
        };
        write(BTreeMap::from([("val".to_string(), TypedValue::Text("kept".to_string()))]))
            .expect("prime the preimage statement before ADD COLUMN");
        storage.migrate(&v3).expect("add nullable text column on the same connection");
        let changes = storage.observer()
            .observe("items", BTreeSet::from([StorageEvent::Update]))
            .expect("observe post-migration write");

        write(BTreeMap::from([("added".to_string(), TypedValue::Null)]))
            .expect("write the added column's unchanged NULL value");

        let change = changes.try_recv().expect("the write emits its notification synchronously");
        assert_eq!(change.row_key, Some(id));
        let changed = change.changed_columns.expect("the preimage supplies changed columns");
        assert!(changed.is_empty(), "{writer}: added NULL is unchanged, but stamped {changed:?}");
    }
}

#[test]
fn inventory_snapshot_after_drop_column_returns_new_shape_inmemory() {
    let storage = InMemoryStorage::new(inmemory_config());
    assert_inventory_snapshot_after_drop_column(&storage, |v2| {
        storage.migrate(v2).expect("drop legacy from drawers and nodes")
    });
}

/// SQLite twin of `inventory_snapshot_after_drop_column_returns_new_shape_inmemory`.
/// The snapshot must select the migrated columns, not the v1 declaration's `legacy`.
#[test]
fn inventory_snapshot_after_drop_column_returns_new_shape_sqlite() {
    let dir = ScratchDir::new("pk_inventory_drop_shape");
    let storage = SqliteStorage::new(sqlite_config(&dir)).expect("open sqlite storage");
    assert_inventory_snapshot_after_drop_column(&storage, |v2| {
        storage.migrate(v2).expect("drop legacy from drawers and nodes")
    });
}

/// InMemory twin of `migrate_drop_column_evicts_cached_row_sqlite`.
#[test]
fn migrate_drop_column_evicts_cached_row_inmemory() {
    let storage = InMemoryStorage::new(inmemory_config());
    let id = Uuid::new_v4();
    let (rows, _hot) = open_seed_warm(&storage, id);

    storage
        .migrate(&items_v2())
        .expect("migrate v1 to v2: drop note");

    assert_note_gone(&*rows, id, "inmemory migrate");
}
