//! `with_indices_dropped` on real SQLite: nesting with the other brackets and
//! with itself, and (with `test-support`) a window racing a foreign transaction.
use crate::with_indices_dropped_support::*;
use persistence_kit::Storage;
#[cfg(feature = "test-support")]
use persistence_kit::{IsolationLevel, SqliteStorage, StorageError};

#[test]
fn nests_with_bulk_writes_either_way() {
    let path = scratch_path();
    let storage = open_storage(&path);
    storage.with_bulk_writes(&mut || {
        storage.with_indices_dropped(&[A], &mut || {
            assert!(index_sql(&path, A).is_none());
            Ok(())
        })?;
        assert!(index_sql(&path, A).is_some());
        Ok(())
    }).expect("indices inside bulk");
    assert!(index_sql(&path, A).is_some());
    storage.with_indices_dropped(&[A], &mut || {
        storage.with_bulk_writes(&mut || {
            assert!(index_sql(&path, A).is_none());
            Ok(())
        })?;
        assert!(index_sql(&path, A).is_none());
        Ok(())
    }).expect("bulk inside indices");
    assert!(index_sql(&path, A).is_some());
}

#[test]
fn nests_with_deferred_checkpoints_either_way() {
    let path = scratch_path();
    let storage = open_storage(&path);
    storage.with_deferred_checkpoints(1000, &mut || {
        storage.with_indices_dropped(&[A], &mut || {
            assert!(index_sql(&path, A).is_none());
            Ok(())
        })?;
        assert!(index_sql(&path, A).is_some());
        Ok(())
    }).expect("indices inside deferred checkpoints");
    storage.with_indices_dropped(&[A], &mut || {
        storage.with_deferred_checkpoints(1000, &mut || {
            assert!(index_sql(&path, A).is_none());
            Ok(())
        })?;
        assert!(index_sql(&path, A).is_none());
        Ok(())
    }).expect("deferred checkpoints inside indices");
    assert!(index_sql(&path, A).is_some());
}

#[test]
fn nested_windows_keep_an_outer_name_dropped() {
    let path = scratch_path();
    let storage = open_storage(&path);
    storage.with_indices_dropped(&[A], &mut || {
        assert!(index_sql(&path, A).is_none());
        storage.with_indices_dropped(&[A, B], &mut || {
            assert!(index_sql(&path, A).is_none());
            assert!(index_sql(&path, B).is_none());
            Ok(())
        })?;
        assert!(index_sql(&path, A).is_none());
        assert!(index_sql(&path, B).is_some());
        Ok(())
    }).expect("nested windows");
    assert!(index_sql(&path, A).is_some());
    assert!(index_sql(&path, B).is_some());
}

#[cfg(feature = "test-support")]
#[test]
fn a_window_waiting_on_a_foreign_transaction_validates_after_its_rollback() {
    use std::sync::{mpsc, Arc};
    let path = scratch_path();
    let storage = Arc::new(SqliteStorage::new(config(&path)).unwrap());
    storage.open(&migration_schema(1, None)).unwrap();
    let (registered_tx, registered_rx) = mpsc::channel();
    let writer = Arc::clone(&storage);
    let transaction = std::thread::spawn(move || {
        writer.transaction(IsolationLevel::Serializable, &mut |_| {
            writer.migrate(&migration_schema(2, Some("a")))?;
            registered_tx.send(()).unwrap();
            // The window thread is parked at the write turn before this block
            // fails, so its validation can only run after the rollback.
            let mut polls = 0;
            while writer.gate_waiter_count() == 0 && polls < 100_000 {
                std::thread::yield_now();
                polls += 1;
            }
            assert!(writer.gate_waiter_count() > 0, "the window never waited at the write turn");
            Err(body_error())
        })
    });
    registered_rx.recv().unwrap();
    let reader = Arc::clone(&storage);
    let window = std::thread::spawn(move || reader.with_indices_dropped(&[A], &mut || Ok(())));
    assert!(matches!(transaction.join().unwrap(), Err(StorageError::InvalidQuery { detail }) if detail == "body failure"));
    let result = window.join().unwrap();
    assert!(matches!(&result, Err(StorageError::InvalidQuery { detail })
        if detail == "with_indices_dropped: index \"idx_a\" is not declared on this storage"), "{result:?}");
}
