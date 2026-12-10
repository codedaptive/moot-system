//! G8: schema, maintenance, bracket and maintenance-write refusals before `activate`.

use super::*;

// ─────────────────────────────────────────────────────────────────
// G8: refusals before activate
// ─────────────────────────────────────────────────────────────────

/// G8 (schema), on a rollback-journal estate: before `activate`, `open` (of
/// the estate's own kit and of a new kit) and `migrate` are `BackendError`,
/// and the file is byte-identical with no sidecar.
fn assert_open_and_migrate_refused_before_activate() {
    let scratch = ScratchDir::new("adm_g8");
    let (path, backup) = plaintext_rollback_fixture(&scratch);
    let before = bytes(&path);

    let storage = admitted(config(&path, &backup, EstateEncryptionConfig::plaintext()));
    let same = storage.open(&schema());
    assert!(is_backend_error(&same), "open of the estate's kit before activate is BackendError: {same:?}");
    let new_kit = storage.open(&other_kit());
    assert!(is_backend_error(&new_kit), "open of a new kit before activate is BackendError: {new_kit:?}");
    let migrated = storage.migrate(&schema_next());
    assert!(is_backend_error(&migrated), "migrate before activate is BackendError: {migrated:?}");
    drop(storage);

    assert_eq!(bytes(&path), before, "the refusals left the file byte-identical");
    assert_no_sidecars(&path);
}

/// G8 (maintenance): on the crashed writer's WAL fixture, `perform_maintenance`
/// before `activate` is `BackendFailure` naming the missing activation, and
/// the main file and the `-wal` (which holds frames the main file lacks) are
/// byte-identical both while the storage is open and after its close: no
/// checkpoint or VACUUM ran. The bytes are compared before the error kind, so
/// a maintenance pass that checkpoints and only then fails still fails here.
fn assert_maintenance_refused_before_activate() {
    let scratch = ScratchDir::new("adm_g8_maint");
    let (path, backup) = crashed_writer_wal_fixture(&scratch);
    let wal_path = sidecar(&path, "-wal");
    let main_before = bytes(&path);
    let wal_before = bytes(&wal_path);

    let storage = admitted(config(&path, &backup, EstateEncryptionConfig::plaintext()));
    let result = storage.perform_maintenance(None, None);
    assert_eq!(bytes(&path), main_before, "maintenance before activate left the main file byte-identical");
    assert_eq!(bytes(&wal_path), wal_before, "maintenance before activate left the -wal byte-identical");
    drop(storage);
    assert_eq!(bytes(&path), main_before, "the main file is byte-identical after the close");
    assert_eq!(bytes(&wal_path), wal_before, "the -wal is byte-identical after the close");

    match result {
        Err(persistence_kit::maintenance::MaintenanceError::BackendFailure { reason }) => {
            assert!(reason.contains(NOT_ACTIVATED_TEXT), "the refusal names the missing activation: {reason}")
        }
        Err(other) => panic!("maintenance before activate must be BackendFailure, got {other:?}"),
        Ok(report) => panic!("maintenance before activate must be refused, got {report:?}"),
    }
}

/// G8 (schema and maintenance): before `activate`, `open`, `migrate` and
/// `perform_maintenance` are refused and leave the estate unchanged. The
/// Swift twin also refuses `normalizeGeometry()`, which this port does not
/// have.
#[test]
fn g8_admitted_storage_refuses_schema_and_maintenance_before_activate() {
    assert_open_and_migrate_refused_before_activate();
    assert_maintenance_refused_before_activate();
}

/// G8 (brackets): `with_bulk_writes` and `with_deferred_checkpoints` before
/// `activate` are refused BEFORE their body runs, naming the missing
/// activation; the file is byte-identical with no sidecar.
fn assert_brackets_refused_before_their_body_on_a_rollback_estate() {
    let scratch = ScratchDir::new("adm_g8_brackets");
    let (path, backup) = plaintext_rollback_fixture(&scratch);
    let before = bytes(&path);

    let storage = admitted(config(&path, &backup, EstateEncryptionConfig::plaintext()));
    let mut bulk_body_ran = false;
    let bulk = storage.with_bulk_writes(&mut || {
        bulk_body_ran = true;
        Ok(())
    });
    assert!(is_not_activated(&bulk), "with_bulk_writes before activate is refused: {bulk:?}");
    assert!(!bulk_body_ran, "the bulk-write body never ran");

    let mut deferred_body_ran = false;
    let deferred = storage.with_deferred_checkpoints(10_000, &mut || {
        deferred_body_ran = true;
        Ok(())
    });
    assert!(is_not_activated(&deferred), "with_deferred_checkpoints before activate is refused: {deferred:?}");
    assert!(!deferred_body_ran, "the deferred-checkpoint body never ran");

    let mut indices_body_ran = false;
    let indices = storage.with_indices_dropped(&["undeclared"], &mut || {
        indices_body_ran = true;
        Ok(())
    });
    assert!(is_not_activated(&indices), "with_indices_dropped before activate is refused: {indices:?}");
    assert!(!indices_body_ran, "the indices-dropped body never ran");
    drop(storage);

    assert_eq!(bytes(&path), before, "the refused brackets left the file byte-identical");
    assert_no_sidecars(&path);
}

/// G8 (the other writing entry points): `rename_schema_kit`, `replay_ladder`,
/// `repair_audit_chronology` and `merge_shard` before `activate` are refused
/// naming the missing activation; the file is byte-identical with no sidecar
/// and the shard path is never created (nothing was attached).
fn assert_rename_replay_repair_and_merge_refused_on_a_rollback_estate() {
    let scratch = ScratchDir::new("adm_g8_writers");
    let (path, backup) = plaintext_rollback_fixture(&scratch);
    let shard = scratch.path().join("shard.sqlite");
    let before = bytes(&path);

    let storage = admitted(config(&path, &backup, EstateEncryptionConfig::plaintext()));
    let renamed = storage.rename_schema_kit(KIT, "admission_renamed");
    assert!(is_not_activated(&renamed), "rename_schema_kit before activate is refused: {renamed:?}");
    let replayed = storage.replay_ladder(&schema_next(), KIT_VERSION);
    assert!(is_not_activated(&replayed), "replay_ladder before activate is refused: {replayed:?}");
    let repaired = storage.repair_audit_chronology(REPAIR_NOW_MS);
    assert!(is_not_activated(&repaired), "repair_audit_chronology before activate is refused: {repaired:?}");
    let merged = storage.merge_shard(&shard.to_string_lossy(), &[]);
    assert!(is_not_activated(&merged), "merge_shard before activate is refused: {merged:?}");
    drop(storage);

    assert_eq!(bytes(&path), before, "the refusals left the file byte-identical");
    assert_no_sidecars(&path);
    assert!(!exists(&shard), "merge_shard attached nothing (the shard was not created)");
}

/// G8 (the Swift twin's WAL shape): on the crashed writer's WAL estate (the
/// `-wal` holds frames the main file lacks) with an EXISTING shard, the bulk
/// and deferred-checkpoint brackets are refused before their body, and
/// `rename_schema_kit`, `replay_ladder`, `repair_audit_chronology` and
/// `merge_shard` are refused naming the missing activation. Closing a bulk
/// bracket would checkpoint and an attached merge would write, so the main
/// file, the `-wal` and the shard stay byte-identical, and the storage still
/// reads its ledger and rows.
fn assert_brackets_and_maintenance_writes_refused_on_a_wal_estate() {
    let scratch = ScratchDir::new("adm_g8_wal_writers");
    let (path, backup) = crashed_writer_wal_fixture(&scratch);
    let wal_path = sidecar(&path, "-wal");
    let shard = scratch.path().join("shard.sqlite");
    existing_shard(&shard);
    let main_before = bytes(&path);
    let wal_before = bytes(&wal_path);
    let shard_before = bytes(&shard);

    let storage = admitted(config(&path, &backup, EstateEncryptionConfig::plaintext()));
    assert_eq!(
        storage.admitted_file_state(),
        Some(SqliteEstateFileState::Plaintext { journal: SqliteJournalFormat::Wal })
    );
    let mut body_ran = false;
    let bulk = storage.with_bulk_writes(&mut || {
        body_ran = true;
        Ok(())
    });
    let deferred = storage.with_deferred_checkpoints(100_000, &mut || {
        body_ran = true;
        Ok(())
    });
    let copy_sql = [r#"INSERT INTO "items" SELECT "id", "val" FROM shard."items""#.to_string()];
    let failures = not_refused(vec![
        ("with_bulk_writes", bulk),
        ("with_deferred_checkpoints", deferred),
        ("rename_schema_kit", storage.rename_schema_kit(KIT, "admission_renamed").map(|_| ())),
        ("replay_ladder", storage.replay_ladder(&schema_next(), KIT_VERSION)),
        ("repair_audit_chronology", storage.repair_audit_chronology(REPAIR_NOW_MS).map(|_| ())),
        ("merge_shard", storage.merge_shard(&shard.to_string_lossy(), &copy_sql)),
    ]);
    assert!(!body_ran, "a refused bracket never runs its body");
    assert_eq!(storage.schema_ledger_version_for(KIT), Ok(SchemaLedgerVersion::Version(KIT_VERSION)));
    storage.open_existing(&schema()).expect("register the kit read-only");
    assert_eq!(storage.row_store().count(ITEMS, None), Ok(3), "the seed row and both WAL rows still read");
    drop(storage);

    assert_eq!(bytes(&path), main_before, "the refused calls did not checkpoint into the main file");
    assert_eq!(bytes(&wal_path), wal_before, "the -wal frames survive the refused calls");
    assert_eq!(bytes(&shard), shard_before, "the shard is untouched");
    assert_eq!(failures, Vec::<String>::new(), "every bracket and maintenance write names the missing activation");
}

/// G8 (brackets and maintenance writes): before `activate`, the bulk and
/// deferred-checkpoint brackets are refused before their body, and the
/// ledger rename, ladder replay, audit repair and shard merge are refused
/// naming the missing activation, on a rollback-journal estate and on a
/// crashed writer's WAL estate, each left byte-identical.
#[test]
fn g8_admitted_storage_refuses_brackets_and_maintenance_writes_before_activate() {
    assert_brackets_refused_before_their_body_on_a_rollback_estate();
    assert_rename_replay_repair_and_merge_refused_on_a_rollback_estate();
    assert_brackets_and_maintenance_writes_refused_on_a_wal_estate();
}
