//! K-674: a DropTable, or a drop and recreate, run by `replay_ladder`.

use super::*;
use super::ladders::{
    dropping_and_recreating_ladder, owner_drops_and_recreates_its_table, owner_drops_its_table, owner_drops_then_fails,
    owner_layout,
};
use super::support::{fresh_storage, owner_state, physically_present, registered, Registered, TABLE};

/// K-674, own kit. A successful replay by the owning kit drops its own table and
/// its target declaration names no table. The table is physically absent, and
/// the registry holds neither its declaration nor its owner entry.
#[test]
fn replay_own_drop_removes_its_declaration_and_owner() {
    let storage = fresh_storage("pk_drop_owner_wb_replay_own");
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    storage
        .replay_ladder(&owner_drops_its_table(), 1)
        .expect("the owner's replayed DropTable succeeds");

    assert!(
        !physically_present(&storage, TABLE),
        "the replayed DropTable must leave no shared_notes table"
    );
    assert_eq!(
        registered(&storage),
        Registered { tables: vec![], owners: BTreeMap::new() },
        "a successful replay by the owning kit must prune its dropped table's declaration and owner"
    );
}

/// K-674, another kit (control). Kit B's replayed 1 -> 2 hop drops `shared_notes`
/// and recreates it with raw DDL. Kit A keeps the declaration and the owner.
/// Known divergence (BUG K-673): settled S-69 requires refusal of another kit's DROP.
/// This control intentionally pins the temporary current successful-drop behavior,
/// not the approved contract. Refusal implementation is held in `pk-declaration-merge-rule`.
#[test]
fn replay_drop_by_another_kit_keeps_the_owners_declaration_and_owner() {
    let storage = fresh_storage("pk_drop_owner_wb_replay_other");
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    storage
        .replay_ladder(&dropping_and_recreating_ladder(), 1)
        .expect("kit B's replayed drop and recreate succeeds");

    assert_eq!(
        registered(&storage),
        owner_state(),
        "kit B's replayed DropTable must leave kit A's declaration and owner in place"
    );
}

/// K-674, re-declared (control). Kit A's replayed 1 -> 2 hop drops and recreates
/// `shared_notes`, and its target declaration names the table again. The
/// declaration and the owner stay registered after the replay.
#[test]
fn replay_drop_and_redeclare_keeps_declaration_and_owner() {
    let storage = fresh_storage("pk_drop_owner_wb_replay_redeclare");
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    storage
        .replay_ladder(&owner_drops_and_recreates_its_table(), 1)
        .expect("kit A's replayed drop and recreate succeeds");

    assert_eq!(
        registered(&storage),
        owner_state(),
        "a re-declared table must stay registered and owned after a replay"
    );
}

/// K-674, failed replay at top level (control). Kit A's replayed 1 -> 2 hop drops
/// `shared_notes`, and its 2 -> 3 hop fails. The replay reports MigrationFailed,
/// and the registry holds the declaration and owner it held before the replay.
#[test]
fn replay_drop_then_failing_hop_keeps_declaration_and_owner() {
    let storage = fresh_storage("pk_drop_owner_wb_replay_fail");
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    let failed = storage.replay_ladder(&owner_drops_then_fails(), 1);
    assert!(
        matches!(&failed, Err(StorageError::MigrationFailed { version: 3, reason })
            if reason.contains("replay_missing_table")),
        "the 2 -> 3 hop must fail the replay at version 3: {failed:?}"
    );

    assert_eq!(
        registered(&storage),
        owner_state(),
        "a failed replay must leave the owner's declaration and owner entry in place"
    );
}

/// K-674, failed replay inside a committing bracket (control). The same failing
/// replay runs inside a bracket that catches its error and returns Ok, so the
/// bracket commits. A failed replay registers nothing, so the owner keeps its
/// declaration and owner entry after the commit.
#[test]
fn replay_drop_then_caught_failure_in_committing_bracket_keeps_declaration_and_owner() {
    let storage = fresh_storage("pk_drop_owner_wb_replay_caught");
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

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

    assert_eq!(
        registered(&storage),
        owner_state(),
        "a failed replay inside a committed bracket must leave the owner's declaration and owner in place"
    );
}

/// K-674, successful replay inside an enclosing transaction. The owner's replayed
/// drop prunes its declaration and owner inside the bracket. The bracket then
/// returns Err on purpose, and the rollback restores the view the bracket began
/// with. The in-bracket state is captured and checked after the bracket returns,
/// before the restore is checked, so a missing prune cannot be hidden by the restore.
#[test]
fn replay_own_drop_prunes_inside_bracket_and_rollback_restores_the_view() {
    let storage = fresh_storage("pk_drop_owner_wb_replay_bracket");
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    let mut replayed = None;
    let mut during = None;
    let outcome = storage.transaction(IsolationLevel::Serializable, &mut |_| {
        replayed = Some(storage.replay_ladder(&owner_drops_its_table(), 1));
        during = Some(registered(&storage));
        Err(StorageError::BackendError {
            underlying: "deliberate rollback in a replay bracket test".to_string(),
        })
    });
    replayed
        .expect("the block ran")
        .expect("the owner's replayed DropTable succeeds inside the bracket");
    assert!(outcome.is_err(), "the block returned Err, so the bracket must roll back");

    let during = during.expect("the block ran");
    assert_eq!(
        during,
        Registered { tables: vec![], owners: BTreeMap::new() },
        "inside the bracket, the owner's replayed DropTable must prune its declaration and owner"
    );
    assert_eq!(
        registered(&storage),
        owner_state(),
        "the rollback must restore the declaration and owner the bracket began with"
    );
}
