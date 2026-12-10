//! K-674: `replay_ladder` drops, recreates and fails, at top level and inside brackets.

use super::*;

/// K-674, own kit. A successful replay by the owning kit drops its own table, and
/// the table is physically absent afterwards. The registry check that tells a
/// pruned declaration from a retained one is in `src/sqlite/drop_owner_tests/replay_drop.rs`.
#[test]
fn sqlite_replay_own_drop_leaves_no_table() {
    let storage = uncached_sqlite_storage!();
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    storage
        .replay_ladder(&owner_drops_its_table(), 1)
        .expect("the owner's replayed DropTable succeeds");

    assert_table_absent(&*storage, TABLE);
}

/// K-674, another kit. Kit B's replayed drop and raw recreate leave kit A's table
/// typed: the seeded row reads its uuid column as a uuid.
/// Known divergence (BUG K-673): settled S-69 requires refusal of another kit's DROP.
/// This control intentionally pins the temporary current successful-drop behavior,
/// not the approved contract. Refusal implementation is held in `pk-declaration-merge-rule`.
#[test]
fn sqlite_replay_cross_kit_drop_keeps_the_owners_table_typed() {
    let storage = uncached_sqlite_storage!();
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    storage
        .replay_ladder(&dropping_and_recreating_ladder(), 1)
        .expect("kit B's replayed drop and recreate succeeds");

    assert_seeded_row_reads_typed(&*storage);
}

/// K-674, re-declared. The owner's replayed drop and recreate names the table
/// again in its target declaration, so the seeded row reads typed afterwards.
#[test]
fn sqlite_replay_drop_and_redeclare_keeps_the_table_typed() {
    let storage = uncached_sqlite_storage!();
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    storage
        .replay_ladder(&owner_drops_and_recreates_its_table(), 1)
        .expect("the owner's replayed drop and recreate succeeds");

    assert_seeded_row_reads_typed(&*storage);
}

/// K-674, failed replay at top level (control). The owner's replayed drop is
/// undone with the failing 2 -> 3 hop, so the row inserted before the replay still
/// reads typed afterwards.
#[test]
fn sqlite_replay_drop_then_failing_hop_keeps_the_row_and_table_typed() {
    let storage = uncached_sqlite_storage!();
    storage.open(&owner_layout()).expect("kit A opens shared_notes");
    insert_seeded_row_as_owner(&*storage);

    let failed = storage.replay_ladder(&owner_drops_then_fails(), 1);
    assert!(
        matches!(&failed, Err(StorageError::MigrationFailed { version: 3, reason })
            if reason.contains("replay_missing_table")),
        "the 2 -> 3 hop must fail the replay at version 3: {failed:?}"
    );

    assert_seeded_row_reads_typed(&*storage);
}

/// K-674, failed replay inside a committing bracket (control). The bracket catches
/// the replay's failure and returns Ok, so it commits. The owner's replayed drop
/// is undone by the replay's own level, and the row reads typed after the commit.
#[test]
fn sqlite_replay_drop_then_caught_failure_in_committing_bracket_keeps_the_row() {
    let storage = uncached_sqlite_storage!();
    storage.open(&owner_layout()).expect("kit A opens shared_notes");
    insert_seeded_row_as_owner(&*storage);

    let mut failed = None;
    let outcome = storage.transaction(IsolationLevel::Serializable, &mut |_| {
        failed = Some(storage.replay_ladder(&owner_drops_then_fails(), 1));
        Ok(())
    });
    outcome.expect("the bracket commits, because it caught the replay's failure");
    assert!(
        matches!(&failed, Some(Err(StorageError::MigrationFailed { version: 3, reason }))
            if reason.contains("replay_missing_table")),
        "the caught replay must fail at version 3: {failed:?}"
    );

    assert_seeded_row_reads_typed(&*storage);
}

/// K-674, replay inside an enclosing transaction. The owner's replayed drop removes
/// `shared_notes` inside the bracket, and the bracket then returns Err on purpose.
/// After the rollback the seeded row reads typed again. The in-bracket registry
/// check is in `src/sqlite/drop_owner_tests/replay_drop.rs`.
#[test]
fn sqlite_replay_own_drop_rolled_back_with_its_bracket_restores_the_row() {
    let storage = uncached_sqlite_storage!();
    storage.open(&owner_layout()).expect("kit A opens shared_notes");
    insert_seeded_row_as_owner(&*storage);

    let mut replayed = None;
    let mut absent_inside = None;
    let outcome = storage.transaction(IsolationLevel::Serializable, &mut |txn| {
        replayed = Some(storage.replay_ladder(&owner_drops_its_table(), 1));
        absent_inside = Some(txn.row_store().query(TABLE, None, &[], None, None).is_err());
        Err(deliberate_rollback())
    });
    replayed
        .expect("the block ran")
        .expect("the owner's replayed DropTable succeeds inside the bracket");
    assert_eq!(
        absent_inside,
        Some(true),
        "the replayed DropTable must remove shared_notes inside the bracket"
    );
    assert!(outcome.is_err(), "the block returned Err, so the bracket must roll back");

    assert_seeded_row_reads_typed(&*storage);
}
