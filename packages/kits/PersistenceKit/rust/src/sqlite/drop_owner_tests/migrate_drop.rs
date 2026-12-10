//! K-641 and K-642: a DropTable, or a drop and recreate, run by `open` and `migrate`.

use super::*;
use super::ladders::{
    dropping_kit_with_historical_drop, dropping_then_failing_ladder, owner_drops_and_recreates_its_table,
    owner_drops_its_table, owner_layout, owner_recreates_then_fails,
};
use super::support::{fresh_storage, owner_state, registered, Registered, DROPPING_KIT};

/// K-641, per hop. Kit A declares `shared_notes`. Kit B's committed 1 -> 2 hop
/// drops the table and recreates it, and its 2 -> 3 hop fails. Kit A keeps the
/// declaration and the owner entry.
#[test]
fn per_hop_drop_by_another_kit_keeps_the_owners_declaration_and_owner() {
    let storage = fresh_storage("pk_drop_owner_wb_hop");
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    let failed = storage.migrate(&dropping_then_failing_ladder());
    assert!(
        matches!(&failed, Err(StorageError::MigrationFailed { version: 3, reason })
            if reason.contains("no_such_column")),
        "kit B's 2 -> 3 hop must fail at version 3: {failed:?}"
    );

    assert_eq!(
        registered(&storage),
        owner_state(),
        "kit B's committed DropTable must leave kit A's declaration and owner in place"
    );
}

/// K-641, final site. Kit A declares `shared_notes`. Kit B reopens with a
/// historical DropTable at its stored version, so no hop runs and only the
/// end-of-apply prune acts. Kit A keeps the declaration and the owner entry.
#[test]
fn final_site_drop_by_another_kit_keeps_the_owners_declaration_and_owner() {
    let storage = fresh_storage("pk_drop_owner_wb_final");
    storage.open(&owner_layout()).expect("kit A opens shared_notes");
    storage
        .open(&SchemaDeclaration::new(DROPPING_KIT, 2, vec![]))
        .expect("kit B opens at version 2 with no migration");
    storage
        .open(&dropping_kit_with_historical_drop())
        .expect("kit B reopens with its historical DropTable");

    assert_eq!(
        registered(&storage),
        owner_state(),
        "the end-of-apply prune must leave kit A's declaration and owner in place"
    );
}

/// K-641, own kit (control). The owning kit's DropTable removes its own table
/// from both the registry and the owner map. The owner check must keep this.
#[test]
fn own_kit_drop_removes_its_declaration_and_owner() {
    let storage = fresh_storage("pk_drop_owner_wb_own");
    storage.open(&owner_layout()).expect("kit A opens shared_notes");
    storage
        .open(&owner_drops_its_table())
        .expect("kit A drops its own table");

    assert_eq!(
        registered(&storage),
        Registered { tables: vec![], owners: BTreeMap::new() },
        "a DropTable by the owning kit must remove its declaration and owner"
    );
}

/// K-642, final site. A ladder whose 1 -> 2 hop drops `shared_notes` and creates
/// it again, with the same table in its target declaration. After the migrate
/// succeeds, the declaration stays registered and the owner is still kit A.
#[test]
fn drop_and_recreate_keeps_declaration_and_owner_after_migrate() {
    let storage = fresh_storage("pk_drop_owner_wb_recreate");
    storage.open(&owner_layout()).expect("kit A opens shared_notes");
    storage
        .open(&owner_drops_and_recreates_its_table())
        .expect("kit A drops and recreates shared_notes");

    assert_eq!(
        registered(&storage),
        owner_state(),
        "a re-declared table must stay registered and owned after the final prune"
    );
}

/// K-642, committed-hop view (control). The drop and recreate runs in the 1 -> 2
/// hop, and a 2 -> 3 hop then fails. The committed view keeps the declaration
/// and the owner, and the owner check must keep it so.
#[test]
fn drop_and_recreate_then_later_hop_failure_keeps_declaration_and_owner() {
    let storage = fresh_storage("pk_drop_owner_wb_recreate_fail");
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    let failed = storage.migrate(&owner_recreates_then_fails());
    assert!(
        matches!(&failed, Err(StorageError::MigrationFailed { version: 3, reason })
            if reason.contains("no_such_column")),
        "the 2 -> 3 hop must fail at version 3: {failed:?}"
    );

    assert_eq!(
        registered(&storage),
        owner_state(),
        "the committed 1 -> 2 hop must keep the re-declared table registered and owned"
    );
}
