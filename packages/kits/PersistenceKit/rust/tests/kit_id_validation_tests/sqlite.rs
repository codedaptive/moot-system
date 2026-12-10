//! Kit-ID validation on SQLite, including `replay_ladder` and rename ownership.

use super::*;

// ─────────────────────────────────────────────────────────────────
// SQLite
// ─────────────────────────────────────────────────────────────────

#[test]
fn sqlite_kit_id_registration_rejects_invalid_without_mutation() {
    registration_refused_on_empty(&*uncached_sqlite_storage!());
}

#[test]
fn sqlite_kit_id_populated_registration_refusal_preserves_state() {
    registration_refused_on_populated(&*uncached_sqlite_storage!());
}

#[test]
fn sqlite_kit_id_rename_rejects_invalid_without_mutation() {
    rename_refused_on_empty(&*uncached_sqlite_storage!());
    rename_refused_on_populated(&*uncached_sqlite_storage!());
}

#[test]
fn sqlite_kit_id_printable_ascii_registration_and_rename() {
    accepted_ids_register_and_rename(&*uncached_sqlite_storage!());
}

#[test]
fn sqlite_kit_id_sql_identifier_failure_precedes_invalid_id() {
    sql_walk_precedes_kit_id(&*uncached_sqlite_storage!());
}

/// `replay_ladder` refuses an invalid kit ID before any hop runs: the stored
/// rows and column list of `things` and the ledger stay as they were.
#[test]
fn sqlite_kit_id_replay_rejects_invalid_without_mutation() {
    let storage = uncached_sqlite_storage!();
    storage.open(&things_at(OLD_KIT)).expect("open OldKit at version 20");
    storage
        .row_store()
        .insert(
            "things",
            BTreeMap::from([
                ("id".to_string(), TypedValue::Uuid(Uuid::new_v4())),
                ("label".to_string(), TypedValue::Text("kept".to_string())),
            ]),
        )
        .expect("insert a thing");
    for bad in REFUSED_KIT_IDS {
        let kits = [OLD_KIT, bad];
        let before = snapshot_state(&*storage, &kits, "things");
        assert_refused(
            storage.replay_ladder(&things_ladder(bad), 10),
            format!("replay_ladder {bad:?}"),
        );
        assert_eq!(
            snapshot_state(&*storage, &kits, "things"),
            before,
            "a refused replay under {bad:?} changed the estate"
        );
    }
}

/// A refused rename leaves table ownership with the old kit: the old kit's
/// migrate still replaces the `drawers` declaration, so `payload_id` reads back
/// as a uuid. Checked for an invalid old ID and for an invalid new ID.
#[test]
fn sqlite_kit_id_invalid_rename_preserves_ownership() {
    for bad in REFUSED_KIT_IDS {
        for (old, new) in [(OLD_KIT, bad), (bad, NEW_KIT)] {
            let storage = uncached_sqlite_storage!();
            storage.open(&base_v1(OLD_KIT)).expect("open OldKit v1");
            assert_rename_refused(&*storage, old, new);
            assert_eq!(
                storage.current_schema_version_for(OLD_KIT),
                Ok(1),
                "a refused rename {old:?} to {new:?} leaves OldKit's row"
            );
            storage
                .migrate(&base_v2(OLD_KIT))
                .expect("OldKit still owns drawers after a refused rename");
            let payload = Uuid::new_v4();
            assert_eq!(
                payload_after_insert(&*storage, payload),
                Some(TypedValue::Uuid(payload)),
                "after a refused rename {old:?} to {new:?}, OldKit's migrate must replace drawers"
            );
        }
    }
}
