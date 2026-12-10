//! `with_indices_dropped` on real SQLite: which indexes a storage has declared
//! (open_existing, replay_ladder, rollback), and the heals and partial-index
//! recreate that read those declarations.
use crate::with_indices_dropped_support::*;
use persistence_kit::{Column, IndexDeclaration, IsolationLevel, SqliteStorage, Storage, StorageError, StoragePredicate};
use rusqlite::OpenFlags;

#[test]
fn a_crash_inside_the_window_heals_at_the_next_writer_open() {
    let path = scratch_path();
    open_storage(&path).close().expect("close initial writer");
    raw(&path, OpenFlags::SQLITE_OPEN_READ_WRITE).execute_batch("DROP INDEX idx_a").expect("simulate crash window");
    assert!(index_sql(&path, A).is_none());
    let storage = open_storage(&path);
    assert_eq!(index_sql(&path, A).as_deref(), Some("CREATE INDEX \"idx_a\" ON \"items\" (\"a\")"));
    storage.close().expect("close reopened writer");
}

#[test]
fn open_existing_registration_survives_rollback() {
    let path = scratch_path();
    let storage = SqliteStorage::new(config(&path)).unwrap();
    storage.open(&migration_schema(1, None)).unwrap();
    let result = storage.transaction(IsolationLevel::Serializable, &mut |_| {
        storage.migrate(&migration_schema(2, Some("a")))?;
        storage.open_existing(&migration_schema(2, Some("a")))?;
        Err(body_error())
    });
    assert!(matches!(result, Err(StorageError::InvalidQuery { detail }) if detail == "body failure"));
    assert!(index_sql(&path, A).is_none());
    let window = storage.with_indices_dropped(&[A], &mut || Ok(()));
    assert!(window.is_ok(), "open_existing registered index: {window:?}");
    assert_eq!(index_sql(&path, A).as_deref(), Some("CREATE INDEX \"idx_a\" ON \"items\" (\"a\")"));
}

#[test]
fn open_existing_same_name_declaration_survives_rollback() {
    let path = scratch_path();
    let storage = SqliteStorage::new(config(&path)).unwrap();
    storage.open(&migration_schema(1, None)).unwrap();
    let result = storage.transaction(IsolationLevel::Serializable, &mut |_| {
        storage.migrate(&migration_schema(2, Some("a")))?;
        storage.open_existing(&migration_schema(2, Some("b")))?;
        Err(body_error())
    });
    assert!(matches!(result, Err(StorageError::InvalidQuery { detail }) if detail == "body failure"));
    let window = storage.with_indices_dropped(&[A], &mut || Ok(()));
    assert!(window.is_ok(), "open_existing registered index: {window:?}");
    assert_eq!(index_sql(&path, A).as_deref(), Some("CREATE INDEX \"idx_a\" ON \"items\" (\"b\")"));
}

#[test]
fn rollback_unregisters_an_index_declared_inside_the_transaction() {
    let path = scratch_path();
    let storage = SqliteStorage::new(config(&path)).unwrap();
    storage.open(&migration_schema(1, None)).unwrap();
    let result = storage.transaction(IsolationLevel::Serializable, &mut |_| {
        storage.migrate(&migration_schema(2, Some("a")))?;
        Err(body_error())
    });
    assert!(matches!(result, Err(StorageError::InvalidQuery { detail }) if detail == "body failure"));
    let result = storage.with_indices_dropped(&[A], &mut || Ok(()));
    assert!(matches!(result, Err(StorageError::InvalidQuery { detail })
        if detail == "with_indices_dropped: index \"idx_a\" is not declared on this storage"));
}

#[test]
fn open_existing_declares_indices() {
    let path = scratch_path();
    open_storage(&path).close().unwrap();
    let storage = SqliteStorage::new(config(&path)).unwrap();
    storage.open_existing(&schema()).unwrap();
    storage.with_indices_dropped(&[A], &mut || {
        assert!(index_sql(&path, A).is_none());
        Ok(())
    }).unwrap();
    assert!(index_sql(&path, A).is_some());
}

#[test]
fn replay_ladder_declares_indices() {
    let path = scratch_path();
    open_storage(&path).close().unwrap();
    let storage = SqliteStorage::new(config(&path)).unwrap();
    storage.replay_ladder(&schema(), 1).unwrap();
    storage.with_indices_dropped(&[A], &mut || {
        assert!(index_sql(&path, A).is_none());
        Ok(())
    }).unwrap();
    assert!(index_sql(&path, A).is_some());
}

#[test]
fn migrate_heals_a_crashed_away_index() {
    let path = scratch_path();
    open_storage(&path).close().unwrap();
    raw(&path, OpenFlags::SQLITE_OPEN_READ_WRITE).execute_batch("DROP INDEX idx_a").unwrap();
    assert!(index_sql(&path, A).is_none());
    let storage = SqliteStorage::new(config(&path)).unwrap();
    storage.migrate(&schema()).unwrap();
    assert_eq!(index_sql(&path, A).as_deref(), Some("CREATE INDEX \"idx_a\" ON \"items\" (\"a\")"));
}

#[test]
fn recreates_a_partial_index() {
    let path = scratch_path();
    let storage = SqliteStorage::new(config(&path)).unwrap();
    let mut declaration = schema();
    declaration.indices = vec![IndexDeclaration::new(A, "items", vec!["a".into()])
        .with_predicate(StoragePredicate::IsNotNull(Column::new("items", "a")))];
    storage.open(&declaration).unwrap();
    let before = index_sql(&path, A).unwrap();
    assert_eq!(before, "CREATE INDEX \"idx_a\" ON \"items\" (\"a\") WHERE \"a\" IS NOT NULL");
    storage.with_indices_dropped(&[A], &mut || {
        assert!(index_sql(&path, A).is_none());
        Ok(())
    }).unwrap();
    assert_eq!(index_sql(&path, A).as_deref(), Some(before.as_str()));
}
