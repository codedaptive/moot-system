//! Migration hops, ladder replays and owner dataset batches nest inside a bracket (SQLite).

use super::*;

// ─── Migration hops and owner dataset batches nest (SQLite) ─────────────────

/// An owner's `migrate` inside its own bracket nests each hop: it succeeds,
/// and when the bracket fails the hop's column and version roll back.
#[test]
fn owner_migration_hop_nests() {
    let fx = sqlite_fixture();
    fx.storage.open(&hop_v1()).unwrap();
    let storage = fx.storage.clone();
    let result = fx.storage.transaction(IsolationLevel::Serializable, &mut |_| {
        storage.migrate(&hop_v2(false))?;
        Err(injected())
    });
    assert!(result.is_err());
    assert_eq!(fx.storage.current_schema_version_for("foreign-write-gate-hop").unwrap(), 1);
    assert!(!has_extra_column(&fx.storage), "the hop's column must roll back with the bracket");
}

/// A hop whose second operation fails leaves neither its first operation nor
/// its version: at top level, and inside a bracket that catches the failure
/// and commits (the bracket's own row commits).
#[test]
fn failing_migration_hop_is_undone_whole() {
    let fx = sqlite_fixture();
    fx.storage.open(&hop_v1()).unwrap();
    assert!(fx.storage.migrate(&hop_v2(true)).is_err());
    assert_eq!(fx.storage.current_schema_version_for("foreign-write-gate-hop").unwrap(), 1);
    assert!(!has_extra_column(&fx.storage), "a failed top-level hop must leave no column");
    let outer = Uuid::new_v4();
    let storage = fx.storage.clone();
    fx.storage
        .transaction(IsolationLevel::Serializable, &mut |txn| {
            txn.row_store().insert("items", row(outer, "outer"))?;
            let failed = storage.migrate(&hop_v2(true));
            assert!(matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })), "the failing hop: {failed:?}");
            Ok(())
        })
        .unwrap();
    assert_eq!(val(&fx.storage, outer).as_deref(), Some("outer"), "the bracket's own row commits");
    assert_eq!(fx.storage.current_schema_version_for("foreign-write-gate-hop").unwrap(), 1);
    assert!(!has_extra_column(&fx.storage), "a failed hop inside a bracket must leave no column");
}

/// An owner's dataset batch that fails mid-way inside a bracket that then
/// commits: the batch is a nested level, so its first row is undone; the
/// bracket's own row commits.
#[test]
fn owner_failing_batch_inside_committing_bracket() {
    use persistence_kit::dataset_store::DatasetSchema;
    let fx = sqlite_fixture();
    let datasets = fx.storage.dataset_store().unwrap();
    let id = Uuid::new_v4();
    datasets
        .create_dataset(
            id,
            &DatasetSchema { columns: vec![ColumnDeclaration::text("name")], primary_key_column: Some("name".into()) },
            &[],
        )
        .unwrap();
    let outer = Uuid::new_v4();
    let dup = BTreeMap::from([("name".to_string(), TypedValue::Text("dup".into()))]);
    fx.storage
        .transaction(IsolationLevel::Serializable, &mut |txn| {
            txn.row_store().insert("items", row(outer, "outer"))?;
            let failed = datasets.append_rows(id, &[dup.clone(), dup.clone()]);
            assert!(matches!(failed, Err(StorageError::DuplicateKey { .. })), "the batch must fail on its duplicate key: {failed:?}");
            Ok(())
        })
        .unwrap();
    assert_eq!(val(&fx.storage, outer).as_deref(), Some("outer"));
    assert!(datasets.query_rows(id, None, &[], None, None, None).unwrap().is_empty(), "the failed batch leaves no row");
}

/// A ladder replay whose hop fails partway is undone whole: at top level, and
/// inside a bracket that catches the failure and commits.
#[test]
fn failing_ladder_replay_is_undone_whole() {
    let scratch = ScratchDir::new("foreign-write-gate");
    let path = scratch.file("gate.sqlite");
    let concrete = Arc::new(
        SqliteStorage::new(EstateConfiguration::new(
            Uuid::new_v4(),
            BackendConfiguration::Sqlite { path, busy_timeout_secs: 5.0 },
        ))
        .expect("open sqlite storage"),
    );
    concrete.open(&schema()).expect("open schema");
    let storage: Arc<dyn Storage> = concrete.clone();
    let _fx = Fixture {
        storage: storage.clone(),
        #[cfg(feature = "test-support")]
        gate_waiter_count: {
            let storage = concrete.clone();
            Box::new(move || storage.gate_waiter_count())
        },
        _dir: None,
    };
    storage.open(&hop_v1()).unwrap();
    assert!(matches!(concrete.replay_ladder(&hop_v2(true), 1), Err(StorageError::MigrationFailed { .. })));
    assert!(!has_extra_column(&storage), "a failed top-level replay must leave no column");
    let outer = Uuid::new_v4();
    let inner_concrete = concrete.clone();
    storage
        .transaction(IsolationLevel::Serializable, &mut |txn| {
            txn.row_store().insert("items", row(outer, "outer"))?;
            assert!(inner_concrete.replay_ladder(&hop_v2(true), 1).is_err(), "the failing replay must fail");
            Ok(())
        })
        .unwrap();
    assert_eq!(val(&storage, outer).as_deref(), Some("outer"), "the bracket's own row commits");
    assert!(!has_extra_column(&storage), "a failed replay inside a bracket must leave no column");
}
