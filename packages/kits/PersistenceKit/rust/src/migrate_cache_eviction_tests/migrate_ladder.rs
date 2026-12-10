//! `migrate` ladders: a failure after a committed hop still evicts, and a same-kit migration refreshes the table declaration.

use super::*;

// ─────────────────────────────────────────────────────────────────
// migrate: a failure after a committed hop still evicts
// ─────────────────────────────────────────────────────────────────

/// SQLite. The 1 -> 2 DropColumn commits; the 2 -> 3 hop fails. `migrate`
/// returns the error, and the warm row must still be evicted.
#[test]
fn migrate_failure_after_committed_hop_evicts_cached_row_sqlite() {
    let dir = ScratchDir::new("pk_migrate_evict_fail");
    let storage = SqliteStorage::new(sqlite_config(&dir)).expect("open sqlite storage");
    let id = Uuid::new_v4();
    let (rows, _hot) = open_seed_warm(&storage, id);

    let failed = storage.migrate(&items_v3_broken());
    assert!(
        failed.is_err(),
        "the 2 -> 3 hop targets no_such_table and must fail; got {failed:?}"
    );
    assert!(
        !sqlite_items_has_note(&estate_path(&dir)),
        "precondition: the 1 -> 2 DropColumn committed before the 2 -> 3 hop failed"
    );

    assert_note_gone(&*rows, id, "sqlite failed migrate");
}

/// InMemory twin of `migrate_failure_after_committed_hop_evicts_cached_row_sqlite`.
#[test]
fn migrate_failure_after_committed_hop_evicts_cached_row_inmemory() {
    let storage = InMemoryStorage::new(inmemory_config());
    let id = Uuid::new_v4();
    let (rows, _hot) = open_seed_warm(&storage, id);

    let failed = storage.migrate(&items_v3_broken());
    assert!(
        failed.is_err(),
        "the 2 -> 3 hop targets no_such_table and must fail; got {failed:?}"
    );
    let base = storage.base_rows();
    assert!(
        !read_row(&*base, id).values.contains_key("note"),
        "precondition: the 1 -> 2 DropColumn committed before the 2 -> 3 hop failed"
    );

    assert_note_gone(&*rows, id, "inmemory failed migrate");
}

// ─────────────────────────────────────────────────────────────────
// migrate: a same-kit migration refreshes the table declaration
// ─────────────────────────────────────────────────────────────────

/// Rust twin of the Swift `sameKitMigrationRefreshesTypedTableDeclaration`. A v2
/// migrate adds a nullable uuid `payload_id` to `typed_rows`, which v1 declared
/// with `id` only. A UUID written to `payload_id` must read back as `Uuid`, so the
/// migrated declaration has to type that column. Uncached, as the Swift test is.
#[test]
fn same_kit_migration_refreshes_typed_table_declaration_sqlite() {
    let dir = ScratchDir::new("pk_typed_decl_refresh");
    let mut config = sqlite_config(&dir);
    config.cache_config = EstateCacheConfig::disabled();
    let storage = SqliteStorage::new(config).expect("open uncached sqlite storage");
    let v1 = SchemaDeclaration::new(
        "TypedMigrationKit",
        1,
        vec![TableDeclaration::new(
            "typed_rows",
            vec![ColumnDeclaration::uuid("id")],
            vec!["id".to_string()],
        )],
    );
    let payload_column = ColumnDeclaration::uuid("payload_id").nullable();
    let v2 = SchemaDeclaration::new(
        "TypedMigrationKit",
        2,
        vec![TableDeclaration::new(
            "typed_rows",
            vec![ColumnDeclaration::uuid("id"), payload_column.clone()],
            vec!["id".to_string()],
        )],
    )
    .with_migrations(vec![Migration {
        from_version: 1,
        to_version: 2,
        operations: vec![SchemaOperation::AddColumn {
            table: "typed_rows".to_string(),
            column: payload_column,
        }],
    }]);

    storage.open(&v1).expect("open v1");
    storage.migrate(&v2).expect("migrate v1 to v2: add payload_id");
    let rows = storage.row_store();
    let row_id = Uuid::new_v4();
    let payload_id = Uuid::new_v4();
    rows.insert(
        "typed_rows",
        BTreeMap::from([
            ("id".to_string(), TypedValue::Uuid(row_id)),
            ("payload_id".to_string(), TypedValue::Uuid(payload_id)),
        ]),
    )
    .expect("insert typed row with payload_id");

    let found = rows
        .query("typed_rows", None, &[], None, None)
        .expect("query typed rows");
    assert_eq!(found.len(), 1, "typed_rows: the inserted row is present");
    assert_eq!(
        found[0].values.get("payload_id"),
        Some(&TypedValue::Uuid(payload_id)),
        "payload_id must decode as Uuid after the same-kit migrate"
    );
}
