//! S-59: a refused or failed migrate leaves no declaration behind, on every backend.

use persistence_kit::inmemory::InMemoryStorage;
use persistence_kit::{IsolationLevel, Storage, StorageError};
use uuid::Uuid;
use crate::common;
use common::{uncached_sqlite_storage, TestDatabase};

use super::support::*;
use super::support_layouts::*;
use super::support_hops::*;
use super::support_records::*;

// ─────────────────────────────────────────────────────────────────
// S-59 (K-568): a refused or failed migrate leaves no declaration behind.
// V1 and V2 run outside a transaction on every backend. V3 and V4 are the same
// two cases caught and committed by the owner, run on SQLite and InMemory. The
// PostgreSQL migrate runs on its own connection and never joins the owner's
// transaction, so its caught-then-committed form is not repeated here; the S-88
// caught-then-committed case (T1, in `s88_first_hop.rs`) runs on PostgreSQL
// with two connections.
// ─────────────────────────────────────────────────────────────────

// ── SQLite ────────────────────────────────────────────────────────

/// S-59 V1 (SQLite). A refused migrate outside a transaction leaves the registry
/// as it was. `drawers` keeps its base layout, `extra` is neither created nor
/// registered, and the ledger stays at version 1. The refusal names the stored
/// version.
#[test]
fn sqlite_ladder_hole_outside_transaction_leaves_declarations() {
    let storage = uncached_sqlite_storage!();
    storage.open(&layout_v1("OldKit")).expect("open OldKit v1");
    let refused = storage.migrate(&hole_layout("OldKit"));
    assert!(
        matches!(refused, Err(StorageError::MigrationFailed { version: 1, .. })),
        "a ladder hole at stored version 1 is refused: {refused:?}"
    );
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 1);
    assert_base_declarations(&*storage);
    assert_table_absent(&*storage, "extra");
}

/// S-59 V2 (SQLite). A hop that fails after its first operation leaves the ledger
/// at version 1 and the base declarations in place. The AddColumn is undone with
/// the hop's savepoint, and the layout that named `payload_id` is not kept.
#[test]
fn sqlite_failed_hop_outside_transaction_leaves_declarations() {
    let storage = uncached_sqlite_storage!();
    storage.open(&layout_v1("OldKit")).expect("open OldKit v1");
    let failed = storage.migrate(&layout_v2_failing_hop("OldKit"));
    assert!(
        matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })),
        "the failing hop reports its target version: {failed:?}"
    );
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 1);
    assert_base_declarations(&*storage);
}

/// S-59 V3 (SQLite). The owner catches the ladder-hole refusal inside a transaction
/// and commits. The commit must keep nothing the refused migrate did, so the
/// post-state matches V1.
#[test]
fn sqlite_ladder_hole_caught_then_committed_leaves_declarations() {
    let storage = uncached_sqlite_storage!();
    storage.open(&layout_v1("OldKit")).expect("open OldKit v1");
    storage
        .transaction(IsolationLevel::Serializable, &mut |_| {
            let refused = storage.migrate(&hole_layout("OldKit"));
            assert!(
                matches!(refused, Err(StorageError::MigrationFailed { version: 1, .. })),
                "a ladder hole at stored version 1 is refused: {refused:?}"
            );
            Ok(())
        })
        .expect("the owner commits after catching the refusal");
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 1);
    assert_base_declarations(&*storage);
    assert_table_absent(&*storage, "extra");
}

/// S-59 V4 (SQLite). The owner catches a failed hop inside a transaction and
/// commits. The commit must keep nothing the failed hop registered, so the
/// post-state matches V2.
#[test]
fn sqlite_failed_hop_caught_then_committed_leaves_declarations() {
    let storage = uncached_sqlite_storage!();
    storage.open(&layout_v1("OldKit")).expect("open OldKit v1");
    storage
        .transaction(IsolationLevel::Serializable, &mut |_| {
            let failed = storage.migrate(&layout_v2_failing_hop("OldKit"));
            assert!(
                matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })),
                "the failing hop reports its target version: {failed:?}"
            );
            Ok(())
        })
        .expect("the owner commits after catching the failed hop");
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 1);
    assert_base_declarations(&*storage);
}

// ── InMemory ──────────────────────────────────────────────────────

/// S-59 V1 (InMemory). A refused migrate outside a transaction creates no table
/// and leaves the ledger at version 1. The ladder-hole check runs before any
/// table is created, so `extra` is absent afterwards.
#[test]
fn inmemory_ladder_hole_outside_transaction_leaves_declarations() {
    let storage = InMemoryStorage::with_estate(Uuid::new_v4());
    storage.open(&layout_v1("OldKit")).expect("open OldKit v1");
    let refused = storage.migrate(&hole_layout("OldKit"));
    assert!(
        matches!(refused, Err(StorageError::MigrationFailed { version: 1, .. })),
        "a ladder hole at stored version 1 is refused: {refused:?}"
    );
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 1);
    assert_table_absent(&storage, "extra");
}

/// S-59 V2 (InMemory), the K-631 pinned first-hop failure. The `score` step
/// backfills the seeded row and the `ref_id` step fails. The hop's effect is
/// undone: the ledger stays at version 1 and the stored row lacks both added
/// columns.
#[test]
fn inmemory_failed_hop_outside_transaction_leaves_declarations() {
    let storage = InMemoryStorage::with_estate(Uuid::new_v4());
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&storage);
    let failed = storage.migrate(&pinned_records_v2(vec![]));
    assert!(
        matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })),
        "the failing hop reports its target version: {failed:?}"
    );
    assert_eq!(storage.current_schema_version_for(OWNER_KIT).unwrap(), 1);
    assert_records_lack(&storage, &["score", "ref_id"], 1);
}

/// S-59 V3 (InMemory). The owner catches the ladder-hole refusal inside a
/// transaction and commits. The refused migrate created no table, so the commit
/// has nothing to keep.
#[test]
fn inmemory_ladder_hole_caught_then_committed_leaves_declarations() {
    let storage = InMemoryStorage::with_estate(Uuid::new_v4());
    storage.open(&layout_v1("OldKit")).expect("open OldKit v1");
    storage
        .transaction(IsolationLevel::Serializable, &mut |_| {
            let refused = storage.migrate(&hole_layout("OldKit"));
            assert!(
                matches!(refused, Err(StorageError::MigrationFailed { version: 1, .. })),
                "a ladder hole at stored version 1 is refused: {refused:?}"
            );
            Ok(())
        })
        .expect("the owner commits after catching the refusal");
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 1);
    assert_table_absent(&storage, "extra");
}

/// S-59 V4 (InMemory). The owner catches the K-631 pinned first-hop failure inside
/// a transaction and commits. The commit keeps nothing the failed hop wrote, so the
/// ledger stays at version 1 and the stored row lacks both added columns.
#[test]
fn inmemory_failed_hop_caught_then_committed_leaves_declarations() {
    let storage = InMemoryStorage::with_estate(Uuid::new_v4());
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&storage);
    storage
        .transaction(IsolationLevel::Serializable, &mut |_| {
            let failed = storage.migrate(&pinned_records_v2(vec![]));
            assert!(
                matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })),
                "the failing hop reports its target version: {failed:?}"
            );
            Ok(())
        })
        .expect("the owner commits after catching the failed hop");
    assert_eq!(storage.current_schema_version_for(OWNER_KIT).unwrap(), 1);
    assert_records_lack(&storage, &["score", "ref_id"], 1);
}

// ── PostgreSQL───────────────────────────────────
//
// Runs only when PERSISTENCEKIT_PG_URL names a scratch server. Without it each
// case returns at once and passes, so a skip is not evidence, unless
// POSTGRES_TEST_REQUIRED is "1", which fails it (`common::pg_base_url`). A live
// run is the only evidence these ran.

/// S-59 V1 (PostgreSQL). The refusal is decided before any hop runs, so the
/// ledger stays at version 1 and `extra` is not created.
#[test]
fn postgres_ladder_hole_outside_transaction_leaves_declarations() {
    let Some(db) = TestDatabase::from_env("postgres_ladder_hole_outside_transaction_leaves_declarations")
    else {
        return;
    };
    let storage = pg_uncached_storage(db.url());
    storage.open(&layout_v1("OldKit")).expect("open OldKit v1");
    let refused = storage.migrate(&hole_layout("OldKit"));
    assert!(
        matches!(refused, Err(StorageError::MigrationFailed { version: 1, .. })),
        "a ladder hole at stored version 1 is refused: {refused:?}"
    );
    assert_eq!(storage.current_schema_version_for("OldKit").unwrap(), 1);
    assert_base_declarations(&storage);
    assert_table_absent(&storage, "extra");
}

/// S-59 V2 (PostgreSQL), the K-631 pinned first-hop failure. The hop runs in its
/// own BEGIN, so its `score` step is rolled back with the failing `ref_id` step. The
/// ledger stays at version 1, and the stored row lacks both added columns.
#[test]
fn postgres_failed_hop_outside_transaction_leaves_declarations() {
    let Some(db) = TestDatabase::from_env("postgres_failed_hop_outside_transaction_leaves_declarations")
    else {
        return;
    };
    let storage = pg_uncached_storage(db.url());
    storage.open(&records_v1()).expect("open records v1");
    seed_one_record(&storage);
    let failed = storage.migrate(&pinned_records_v2(vec![]));
    assert!(
        matches!(failed, Err(StorageError::MigrationFailed { version: 2, .. })),
        "the failing hop reports its target version: {failed:?}"
    );
    assert_eq!(storage.current_schema_version_for(OWNER_KIT).unwrap(), 1);
    assert_records_lack(&storage, &["score", "ref_id"], 1);
}
