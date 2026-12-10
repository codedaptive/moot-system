//! K-641 and K-642 through migrate and open: a DropTable keeps another kit's table typed and a drop-and-recreate stays registered.

use super::*;

/// K-641, per hop. Kit A declares `shared_notes`. Kit B's committed 1 -> 2 hop
/// drops the table, recreates it and seeds a row, and its 2 -> 3 hop fails. The
/// table keeps its uuid layout for kit A.
#[test]
fn sqlite_cross_kit_drop_per_hop_keeps_the_owners_table_typed() {
    let storage = uncached_sqlite_storage!();
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    let failed = storage.migrate(&dropping_then_failing_ladder());
    assert!(
        matches!(&failed, Err(StorageError::MigrationFailed { version: 3, reason })
            if reason.contains("no_such_column")),
        "kit B's 2 -> 3 hop must fail at version 3: {failed:?}"
    );
    assert_eq!(
        storage.current_schema_version_for(DROPPING_KIT).unwrap(),
        2,
        "kit B's committed 1 -> 2 hop stays in the ledger"
    );

    assert_seeded_row_reads_typed(&*storage);
}

/// K-641, final site. Kit A seeds a row while it is registered. Kit B then
/// reopens at version 2 with a historical DropTable in its declaration, so no
/// hop runs and only the end-of-apply prune can act on the table. Kit A's uuid
/// layout must survive it.
#[test]
fn sqlite_cross_kit_drop_at_final_site_keeps_the_owners_table_typed() {
    let storage = uncached_sqlite_storage!();
    storage.open(&owner_layout()).expect("kit A opens shared_notes");
    insert_seeded_row_as_owner(&*storage);
    storage
        .open(&SchemaDeclaration::new(DROPPING_KIT, 2, vec![]))
        .expect("kit B opens at version 2 with no migration");
    storage
        .open(&dropping_kit_with_historical_drop())
        .expect("kit B reopens with its historical DropTable");
    assert_eq!(
        storage.current_schema_version_for(DROPPING_KIT).unwrap(),
        2,
        "kit B stays at version 2, with no hop run"
    );

    assert_seeded_row_reads_typed(&*storage);
}

/// K-641, own kit (control). The owning kit's DropTable prunes its own table:
/// the table is unregistered and physically absent. The owner check must keep
/// this case.
#[test]
fn sqlite_own_kit_drop_unregisters_its_table_and_leaves_no_table() {
    let storage = uncached_sqlite_storage!();
    storage.open(&owner_layout()).expect("kit A opens shared_notes");
    storage
        .open(&owner_drops_its_table())
        .expect("kit A drops its own table");
    assert_eq!(
        storage.current_schema_version_for(OWNER_KIT).unwrap(),
        2,
        "kit A's ledger reaches version 2"
    );
    assert_table_absent(&*storage, TABLE);
}

/// K-642, final site. A ladder whose 1 -> 2 hop drops `shared_notes`, creates
/// it again and seeds a row, with the same table in its target declaration.
/// After the migrate succeeds, the table stays registered under its kit and the
/// seeded row reads typed.
#[test]
fn sqlite_drop_and_recreate_keeps_the_table_registered_after_migrate() {
    let storage = uncached_sqlite_storage!();
    storage.open(&owner_layout()).expect("kit A opens shared_notes");
    storage
        .open(&owner_drops_and_recreates_its_table())
        .expect("kit A drops and recreates shared_notes");
    assert_eq!(
        storage.current_schema_version_for(OWNER_KIT).unwrap(),
        2,
        "kit A's ledger reaches version 2"
    );

    assert_seeded_row_reads_typed(&*storage);
}

/// K-642, committed-hop view (control). The same drop and recreate runs in the
/// 1 -> 2 hop, and a 2 -> 3 hop then fails. No end-of-apply prune runs after the
/// failure, and the committed view keeps the table as typed. The owner check must
/// keep this control.
#[test]
fn sqlite_drop_and_recreate_then_later_hop_failure_keeps_the_table_typed() {
    let storage = uncached_sqlite_storage!();
    storage.open(&owner_layout()).expect("kit A opens shared_notes");

    let failed = storage.migrate(&owner_recreates_then_fails());
    assert!(
        matches!(&failed, Err(StorageError::MigrationFailed { version: 3, reason })
            if reason.contains("no_such_column")),
        "the 2 -> 3 hop must fail at version 3: {failed:?}"
    );
    assert_eq!(
        storage.current_schema_version_for(OWNER_KIT).unwrap(),
        2,
        "the ledger stays at the committed version 2"
    );

    assert_seeded_row_reads_typed(&*storage);
}
