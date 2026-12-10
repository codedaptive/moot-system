//! G3-G6 and G9: what admission reads and leaves unchanged on rollback-journal, WAL, absent and empty files, and what `activate` sets up.

use super::*;

// ─────────────────────────────────────────────────────────────────
// G3: a refused admission leaves a rollback-journal file byte-identical
// ─────────────────────────────────────────────────────────────────

/// G3: admit a plaintext rollback-journal file, read its ledger and catalog,
/// drop it. The file is byte-identical, bytes 18-19 are still `01 01`, no
/// sidecar was created, and the state was `Plaintext { Rollback }`.
#[test]
fn g3_refused_admission_leaves_rollback_journal_file_byte_identical() {
    let scratch = ScratchDir::new("adm_g3");
    let (path, backup) = plaintext_rollback_fixture(&scratch);
    let before = bytes(&path);

    let storage = admitted(config(&path, &backup, EstateEncryptionConfig::plaintext()));
    assert_eq!(
        storage.admitted_file_state(),
        Some(SqliteEstateFileState::Plaintext { journal: SqliteJournalFormat::Rollback })
    );
    assert_eq!(storage.schema_ledger_version_for(KIT), Ok(SchemaLedgerVersion::Version(KIT_VERSION)));
    assert_eq!(storage.table_exists(ITEMS), Ok(true));
    drop(storage);

    assert_eq!(bytes(&path), before, "the refused admission leaves the file byte-identical");
    assert_eq!(header_18_19(&path), ROLLBACK_HEADER, "the journal mode is unchanged (01 01)");
    assert_no_sidecars(&path);
}

// ─────────────────────────────────────────────────────────────────
// G4: the admission's close keeps a crashed writer's WAL frames (#1438)
// ─────────────────────────────────────────────────────────────────

/// G4: on the crashed writer's WAL fixture, admit, read the rows (visible
/// through the WAL), drop: the main file and the `-wal` are byte-identical.
#[test]
fn g4_admission_close_keeps_a_crashed_writers_wal_frames() {
    let scratch = ScratchDir::new("adm_g4");
    let (path, backup) = crashed_writer_wal_fixture(&scratch);
    let wal_path = sidecar(&path, "-wal");
    let wal_before = bytes(&wal_path);
    let main_before = bytes(&path);

    let storage = admitted(config(&path, &backup, EstateEncryptionConfig::plaintext()));
    assert_eq!(
        storage.admitted_file_state(),
        Some(SqliteEstateFileState::Plaintext { journal: SqliteJournalFormat::Wal })
    );
    storage.open_existing(&schema()).expect("register the kit read-only");
    assert_eq!(val(&storage, "wal-1").as_deref(), Some("in the wal"), "the WAL rows are visible");
    assert_eq!(storage.row_store().count(ITEMS, None), Ok(3), "the seed row and both WAL rows read");
    drop(storage);

    assert_eq!(bytes(&path), main_before, "the admission's close did not checkpoint into the main file");
    assert_eq!(bytes(&wal_path), wal_before, "the crashed writer's -wal frames survive");
}

// ─────────────────────────────────────────────────────────────────
// G5: admit on an absent path
// ─────────────────────────────────────────────────────────────────

/// G5: the file is absent in an existing directory. `admit` returns `None`
/// and the directory stays empty: no file, sidecar or key.
#[test]
fn g5_admit_on_absent_file_returns_nil_and_creates_nothing() {
    let scratch = ScratchDir::new("adm_g5_file");
    let backup = backup_in(&scratch);
    let dir = estates_in(&scratch);
    let path = dir.join("estate.sqlite");

    assert_admits_none(config(&path, &backup, EstateEncryptionConfig::plaintext()));
    assert_eq!(snapshot(&dir), BTreeMap::new(), "nothing was created in the estate directory");
    assert!(!exists(&backup_dir(&scratch)), "no backup record was created");
}

/// G5: the parent directory is absent too. `admit` returns `None` and creates
/// neither the directory nor the file.
#[test]
fn g5_admit_under_absent_parent_returns_nil_and_creates_nothing() {
    let scratch = ScratchDir::new("adm_g5_parent");
    let backup = backup_in(&scratch);
    let parent = scratch.path().join("missing");
    let path = parent.join("estate.sqlite");

    assert_admits_none(config(&path, &backup, EstateEncryptionConfig::plaintext()));
    assert!(!exists(&parent), "the parent directory was not created");
    assert!(!exists(&path), "the file was not created");
}

// ─────────────────────────────────────────────────────────────────
// G6: activate runs the deferred setup
// ─────────────────────────────────────────────────────────────────

/// G6: on an admitted rollback-journal file, a write before `activate` is
/// `BackendError` and leaves the file byte-identical. After `activate` the
/// header reads `02 02`, `journal_mode` is `wal`, `foreign_keys` is on for the
/// storage's connection, and the write succeeds.
#[test]
fn g6_activate_runs_the_deferred_setup() {
    let scratch = ScratchDir::new("adm_g6");
    let (path, backup) = plaintext_rollback_fixture(&scratch);
    let before = bytes(&path);

    let storage = admitted(config(&path, &backup, EstateEncryptionConfig::plaintext()));
    storage.open_existing(&schema()).expect("register the kit read-only");
    let early = storage.row_store().insert(ITEMS, row("early", "refused"));
    assert!(is_backend_error(&early), "a write before activate is BackendError: {early:?}");
    assert_eq!(bytes(&path), before, "the refused write left the file unchanged");

    storage.activate().expect("activate");
    assert_eq!(header_18_19(&path), WAL_HEADER, "activate switched the file to WAL (02 02)");
    let mode: String = persistence_kit::sqlite_open_v2(&path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
        .expect("raw read-only open")
        .expect("raw read-only connection")
        .query_row("PRAGMA journal_mode", [], |r| r.get(0))
        .expect("read journal_mode");
    assert_eq!(mode, "wal", "journal_mode is wal after activate");

    storage.row_store().insert(ITEMS, row("late", "accepted")).expect("a write after activate succeeds");
    assert_eq!(val(&storage, "late").as_deref(), Some("accepted"));

    let probe = storage.open(&foreign_key_probe());
    assert!(
        matches!(&probe, Err(e) if format!("{e:?}").contains("FOREIGN KEY")),
        "foreign_keys is on after activate: the orphan child insert must fail, got {probe:?}"
    );
}

// ─────────────────────────────────────────────────────────────────
// G9: an empty file
// ─────────────────────────────────────────────────────────────────

/// G9: `admit` on a zero-length file reports `Empty` and leaves it zero bytes.
#[test]
fn g9_admit_on_zero_byte_file_reports_empty_and_leaves_it_empty() {
    let scratch = ScratchDir::new("adm_g9");
    let backup = backup_in(&scratch);
    let path = estates_in(&scratch).join("estate.sqlite");
    std::fs::write(&path, b"").expect("create the empty file");

    let storage = admitted(config(&path, &backup, EstateEncryptionConfig::plaintext()));
    assert_eq!(storage.admitted_file_state(), Some(SqliteEstateFileState::Empty));
    drop(storage);

    assert_eq!(std::fs::metadata(&path).expect("stat").len(), 0, "the empty file stays zero bytes");
}
