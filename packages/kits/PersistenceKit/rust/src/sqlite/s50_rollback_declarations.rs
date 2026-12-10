//! Unit tests: a rolled-back transaction restores the table declarations.

//! Whitebox checks of the declaration state that a rolled-back level
//! restores.
//!
//! `Inner` keeps three declaration states that a migrate changes: the
//! registered primary schema (`schema`), its tables and indices, which
//! merge across kits, and the owning kit of each table (`table_kit_ids`).
//! The contract is that a level returning Err puts all of them back to the
//! state the level began with. The integration tests in `rust/tests`
//! observe the same state only through typed reads and the inventory
//! snapshot. These tests read `Inner` directly, so a failing assertion
//! names the state that was not restored.
//!
//! Each test has one shape. Set up a storage, take a snapshot, run a
//! migrate inside a level that returns Err, check the migrate's effect
//! inside the level, then compare the snapshot after the rollback. The
//! in-level check runs first, so a failed restore assertion can only mean
//! the restore did not happen.
use super::*;
use crate::schema::{ColumnDeclaration, Migration, SchemaOperation};
use crate::test_scratch::{ScratchDir, Scratched};

/// The kit every fixture declares under. A migrate replaces a table's
/// declaration only when the migrating kit owns that table, so the open and
/// the migrate in each test use this one id.
const KIT: &str = "Kit";

/// Every declaration state a rollback has to restore, read from `Inner`.
struct Declarations {
    /// Kit id and version of the registered primary schema. `None` while
    /// `Inner::schema` is unset, which holds until the first `open` or
    /// `migrate` on the storage.
    primary: Option<(String, i32)>,
    /// The tables of `Inner::schema`, each as its `Debug` text. The
    /// declaration types derive `Debug` but not `PartialEq`. The derived
    /// `Debug` lists every field in declaration order, so equal text means
    /// equal declarations.
    tables: Vec<String>,
    /// The indices of `Inner::schema`, each as its `Debug` text.
    indices: Vec<String>,
    /// `Inner::table_kit_ids`: the owning kit of each table name.
    owners: BTreeMap<String, String>,
}

/// Read the declaration state. This takes the connection lock. A
/// transaction block runs without that lock, so the block may call this.
fn declarations(storage: &SqliteStorage) -> Declarations {
    let inner = storage.inner.lock().unwrap();
    let schema = inner.schema.as_ref();
    Declarations {
        primary: schema.map(|s| (s.kit_id.clone(), s.version)),
        tables: schema.map_or_else(Vec::new, |s| {
            s.tables.iter().map(|t| format!("{t:?}")).collect()
        }),
        indices: schema.map_or_else(Vec::new, |s| {
            s.indices.iter().map(|i| format!("{i:?}")).collect()
        }),
        owners: inner.table_kit_ids.clone(),
    }
}

/// Assert that `after` matches `before` in each declaration state. Each
/// state has its own assertion, so a failure names the state.
fn assert_restored(before: &Declarations, after: &Declarations) {
    assert_eq!(
        after.primary, before.primary,
        "inner.schema: the registered primary schema must be restored"
    );
    assert_eq!(
        after.tables, before.tables,
        "inner.schema.tables must be restored to the tables the level began with"
    );
    assert_eq!(
        after.indices, before.indices,
        "inner.schema.indices must be restored to the indices the level began with"
    );
    assert_eq!(
        after.owners, before.owners,
        "inner.table_kit_ids must be restored to the owners the level began with"
    );
}

/// A new SQLite storage on a scratch file. The returned value owns the
/// scratch directory, and it drops the storage (closing the connection)
/// before the directory is removed.
fn fresh_storage(tag: &str) -> Scratched<SqliteStorage> {
    let dir = ScratchDir::new(tag);
    let path = dir.file("estate.sqlite");
    let storage = SqliteStorage::new(EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Sqlite { path, busy_timeout_secs: 5.0 },
    ))
    .expect("sqlite storage");
    Scratched::new(storage, dir)
}

/// The error that rolls a level back.
fn deliberate_rollback() -> StorageError {
    StorageError::BackendError {
        underlying: "deliberate rollback in a declaration rollback test".to_string(),
    }
}

fn drawers() -> TableDeclaration {
    TableDeclaration::new("drawers", vec![ColumnDeclaration::uuid("id")], vec!["id".to_string()])
}

fn nodes() -> TableDeclaration {
    TableDeclaration::new("nodes", vec![ColumnDeclaration::uuid("id")], vec!["id".to_string()])
}

fn drawers_id_index() -> IndexDeclaration {
    IndexDeclaration::new("drawers_id_idx", "drawers", vec!["id".to_string()])
}

#[test]
fn sqlite_index_ddl_ignores_collation() {
    let index = IndexDeclaration::new(
        "idx_items_mixed",
        "items",
        vec!["label".into(), "number".into(), "generated_label".into()],
    ).with_collation(crate::schema::IndexCollation::ByteOrder);
    let sql = create_index_sql(&index).unwrap();
    assert_eq!(sql, "CREATE INDEX IF NOT EXISTS \"idx_items_mixed\" ON \"items\" (\"label\", \"number\", \"generated_label\")");
    assert!(!sql.contains("COLLATE"));
}

/// Version 1 of `KIT`: `drawers`, `nodes` and one index, with no hops. An
/// open at version 1 stamps the kit's ledger row at 1 and runs no hop.
fn base_layout() -> SchemaDeclaration {
    SchemaDeclaration::new(KIT, 1, vec![drawers(), nodes()]).with_indices(vec![drawers_id_index()])
}

/// Version 2 of `KIT`. The 1 -> 2 hop adds a nullable `payload_id` to
/// `drawers`. The declaration also replaces `drawers` with that column,
/// adds the `tags` table, and adds an index on `payload_id`. Each declaration
/// change here is one the rollback must undo: the replaced `drawers`, the
/// added `tags`, and the added index.
fn grown_layout() -> SchemaDeclaration {
    let payload = ColumnDeclaration::uuid("payload_id").nullable();
    SchemaDeclaration::new(
        KIT,
        2,
        vec![
            TableDeclaration::new(
                "drawers",
                vec![ColumnDeclaration::uuid("id"), payload.clone()],
                vec!["id".to_string()],
            ),
            nodes(),
            TableDeclaration::new(
                "tags",
                vec![ColumnDeclaration::uuid("id"), ColumnDeclaration::text("label")],
                vec!["id".to_string()],
            ),
        ],
    )
    .with_indices(vec![
        drawers_id_index(),
        IndexDeclaration::new("drawers_payload_idx", "drawers", vec!["payload_id".to_string()]),
    ])
    .with_migrations(vec![Migration {
        from_version: 1,
        to_version: 2,
        operations: vec![SchemaOperation::AddColumn {
            table: "drawers".to_string(),
            column: payload,
        }],
    }])
}

/// Version 2 of `KIT`. It declares only `drawers`, and its 1 -> 2 hop drops
/// `nodes`. The migrate's prune then removes `nodes` from the registered
/// tables and from the owners, after the hops have run.
fn dropping_nodes_layout() -> SchemaDeclaration {
    SchemaDeclaration::new(KIT, 2, vec![drawers()])
        .with_indices(vec![drawers_id_index()])
        .with_migrations(vec![Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![SchemaOperation::DropTable { name: "nodes".to_string() }],
        }])
}

/// A migrate that replaces a table, adds a table and adds an index, inside a
/// level that returns Err, leaves the registered tables and indices and the
/// table owners as the level began them.
#[test]
fn sqlite_rolled_back_migrate_restores_tables_indices_and_owners() {
    let storage = fresh_storage("pk_s50_restore");
    storage.open(&base_layout()).expect("open the base layout");
    let before = declarations(&storage);
    assert_eq!(before.tables.len(), 2, "precondition: open registers drawers and nodes");
    assert_eq!(before.indices.len(), 1, "precondition: open registers drawers_id_idx");

    let mut migrated = None;
    let mut during = None;
    let outcome = storage.transaction(IsolationLevel::Serializable, &mut |_| {
        migrated = Some(storage.migrate(&grown_layout()));
        during = Some(declarations(&storage));
        Err(deliberate_rollback())
    });
    migrated
        .expect("the block ran")
        .expect("the migrate succeeds inside the level before the rollback");
    assert!(outcome.is_err(), "the block returned Err, so the level must roll back");

    // The migrate's declarations were merged before the rollback. This is
    // checked first, so a restore failure cannot come from a migrate that
    // never ran.
    let during = during.expect("the block ran");
    assert_eq!(during.tables.len(), 3, "the migrate added tags");
    assert_eq!(during.indices.len(), 2, "the migrate added drawers_payload_idx");
    assert_eq!(
        during.owners.get("tags").map(String::as_str),
        Some(KIT),
        "the migrate gave tags to Kit"
    );

    assert_restored(&before, &declarations(&storage));
}

/// A migrate on a storage that has never registered a schema, inside a level
/// that returns Err, leaves the primary schema unset again. The migrate alone
/// reaches this state, with no `open` first.
#[test]
fn sqlite_rolled_back_migrate_on_fresh_storage_restores_no_registered_schema() {
    let storage = fresh_storage("pk_s50_fresh");
    let before = declarations(&storage);
    assert_eq!(before.primary, None, "precondition: a new storage has no registered schema");

    let mut migrated = None;
    let mut during = None;
    let outcome = storage.transaction(IsolationLevel::Serializable, &mut |_| {
        migrated = Some(storage.migrate(&base_layout()));
        during = Some(declarations(&storage));
        Err(deliberate_rollback())
    });
    migrated
        .expect("the block ran")
        .expect("the migrate succeeds inside the level before the rollback");
    assert!(outcome.is_err(), "the block returned Err, so the level must roll back");

    let during = during.expect("the block ran");
    assert_eq!(
        during.primary,
        Some((KIT.to_string(), 1)),
        "the migrate registered Kit at version 1 before the rollback"
    );

    assert_restored(&before, &declarations(&storage));
}

/// A migrate that drops a table, inside a level that returns Err, leaves the
/// dropped table registered again, under its owner. The prune that follows
/// the hops runs inside the level, and the rollback must undo it.
#[test]
fn sqlite_rolled_back_drop_table_restores_pruned_table_and_owner() {
    let storage = fresh_storage("pk_s50_drop");
    storage.open(&base_layout()).expect("open the base layout");
    let before = declarations(&storage);
    assert_eq!(before.tables.len(), 2, "precondition: open registers drawers and nodes");
    assert_eq!(
        before.owners.get("nodes").map(String::as_str),
        Some(KIT),
        "precondition: Kit owns nodes"
    );

    let mut migrated = None;
    let mut during = None;
    let outcome = storage.transaction(IsolationLevel::Serializable, &mut |_| {
        migrated = Some(storage.migrate(&dropping_nodes_layout()));
        during = Some(declarations(&storage));
        Err(deliberate_rollback())
    });
    migrated
        .expect("the block ran")
        .expect("the migrate succeeds inside the level before the rollback");
    assert!(outcome.is_err(), "the block returned Err, so the level must roll back");

    // The prune ran inside the level: nodes is gone from the registered
    // tables and from the owners. Checked first, as in the test above.
    let during = during.expect("the block ran");
    assert_eq!(during.tables.len(), 1, "the migrate pruned nodes from the tables");
    assert!(!during.owners.contains_key("nodes"), "the migrate pruned nodes' owner");

    assert_restored(&before, &declarations(&storage));
}
