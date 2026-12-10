//! S-88 (T1): a failed first hop leaves no new table, on every backend.

use persistence_kit::inmemory::InMemoryStorage;
use persistence_kit::{IsolationLevel, Storage, StorageError};
use uuid::Uuid;
use crate::common;
use common::{uncached_sqlite_storage, TestDatabase};

use super::support::*;
use super::support_records::*;
use super::support_hop_targets::*;
use super::support_hop_asserts::*;

// ─────────────────────────────────────────────────────────────────
// S-88 (T1) and S-89 (T2). Both run on the `records` base (`support_records.rs`), opened under
// OWNER_KIT with one seeded row.
//
// S-88: when a migrate has a pending hop, its declared tables and their triggers
// are created inside the first pending hop's transaction. A failed first hop
// therefore leaves no new table.
//
// S-89: after each hop commits, the backend registers the declarations that hop
// produced. A later hop's failure leaves the registry matching the committed
// schema.
//
// The registry is crate-private. The tests observe it through typed reads and
// writes: a column the registry names reads back as its declared type, and a table
// the registry does not name reads back as text (SQLite) or fails to read
// (PostgreSQL, which selects the registered columns).
// ─────────────────────────────────────────────────────────────────

/// S-88 T1 (InMemory). The first hop's `score` step backfills the seeded row, and
/// its `ref_id` step fails. InMemory creates `side_table` before the first hop runs,
/// so the failure must take `side_table` back out.
#[test]
fn inmemory_failed_first_hop_outside_transaction_drops_new_table() {
    let storage = InMemoryStorage::with_estate(Uuid::new_v4());
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&storage);
    let failed = storage.migrate(&first_hop_target());
    assert!(
        matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })),
        "the first hop fails at version 2: {failed:?}"
    );
    assert_first_hop_left_no_new_table(&storage);
}

/// S-88 T1 (InMemory), caught and committed. The owner catches the failed first
/// hop inside a transaction and commits. The commit keeps no `side_table`.
#[test]
fn inmemory_failed_first_hop_caught_then_committed_drops_new_table() {
    let storage = InMemoryStorage::with_estate(Uuid::new_v4());
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&storage);
    storage
        .transaction(IsolationLevel::Serializable, &mut |_| {
            let failed = storage.migrate(&first_hop_target());
            assert!(
                matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })),
                "the first hop fails at version 2: {failed:?}"
            );
            Ok(())
        })
        .expect("the owner commits after catching the failed first hop");
    assert_first_hop_left_no_new_table(&storage);
}

/// S-88 T1 (SQLite). The S-88 rule puts `side_table`'s creation inside the first
/// hop's savepoint, so the failed hop rolls it back.
#[test]
fn sqlite_failed_first_hop_outside_transaction_drops_new_table() {
    let storage = uncached_sqlite_storage!();
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&*storage);
    let failed = storage.migrate(&first_hop_target());
    assert!(
        matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })),
        "the first hop fails at version 2: {failed:?}"
    );
    assert_first_hop_left_no_new_table(&*storage);
}

/// S-88 T1 (SQLite), caught and committed. The hops run as savepoints inside the
/// owner's transaction. The failed first hop's savepoint takes `side_table` back
/// out, and the owner's commit keeps nothing of it.
#[test]
fn sqlite_failed_first_hop_caught_then_committed_drops_new_table() {
    let storage = uncached_sqlite_storage!();
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&*storage);
    storage
        .transaction(IsolationLevel::Serializable, &mut |_| {
            let failed = storage.migrate(&first_hop_target());
            assert!(
                matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })),
                "the first hop fails at version 2: {failed:?}"
            );
            Ok(())
        })
        .expect("the owner commits after catching the failed first hop");
    assert_first_hop_left_no_new_table(&*storage);
}

/// S-88 T1 (PostgreSQL). The first hop runs in its own BEGIN, so `side_table`
/// created inside it is rolled back with the failed hop.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn postgres_failed_first_hop_outside_transaction_drops_new_table() {
    let Some(db) = TestDatabase::from_env("postgres_failed_first_hop_outside_transaction_drops_new_table")
    else {
        return;
    };
    let storage = pg_uncached_storage(db.url());
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&storage);
    let failed = storage.migrate(&first_hop_target());
    assert!(
        matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })),
        "the first hop fails at version 2: {failed:?}"
    );
    assert_first_hop_left_no_new_table(&storage);
}

/// S-88 T1 (PostgreSQL), caught and committed. The migrate never joins the owner's
/// transaction, so it runs on the second connection of a two-connection pool. The
/// owner then commits and keeps nothing of the failed first hop.
#[test]
fn postgres_failed_first_hop_caught_then_committed_drops_new_table() {
    let Some(db) = TestDatabase::from_env("postgres_failed_first_hop_caught_then_committed_drops_new_table")
    else {
        return;
    };
    let storage = pg_uncached_storage_with_pool(db.url(), 2);
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&storage);
    storage
        .transaction(IsolationLevel::Serializable, &mut |_| {
            let failed = storage.migrate(&first_hop_target());
            assert!(
                matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })),
                "the first hop fails at version 2: {failed:?}"
            );
            Ok(())
        })
        .expect("the owner commits after catching the failed first hop");
    assert_first_hop_left_no_new_table(&storage);
}
