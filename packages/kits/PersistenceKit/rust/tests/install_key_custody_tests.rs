//! `ensure_install_key`: the install-key custody guard.
//!
//! When `<estates_dir>/db.key` is absent, `ensure_install_key` scans the
//! estates directory for evidence of an encrypted estate
//! (`estate_encryption::encrypted_estate_in`) before it mints a key. A new key
//! cannot open an estate encrypted with the old one, so minting beside such an
//! estate would strand it. The call refuses with `BackendUnavailable`, names the
//! estate it found, and writes nothing. A scan that cannot run also refuses, and
//! writes nothing either. An existing valid `db.key` is returned without the scan,
//! so an encrypted estate beside an existing key is fine.
//!
//! Cases check the error variant, the applicable contract text, and whether
//! `db.key` was written.

use crate::common;

use common::ScratchDir;
use persistence_kit::{ensure_install_key, StorageError};
use std::path::Path;

/// The encrypted-estate manifest body the scan treats as evidence.
const ENCRYPTED_MANIFEST: &str = r#"{"encryption":"encrypted"}"#;

/// A 4096-byte database image with no SQLite header: the shape of a
/// whole-file-encrypted estate, whose first 16 bytes are ciphertext.
fn ciphertext_database() -> Vec<u8> {
    vec![0xA5u8; 4096]
}

/// A plaintext SQLite database: the 16-byte header, zero-padded to one page.
fn plaintext_database() -> Vec<u8> {
    let mut bytes = b"SQLite format 3\0".to_vec();
    bytes.resize(4096, 0);
    bytes
}

/// The refusal reason for `estate` found in `estates_dir`. The wording is fixed
/// by the contract: the operator reads it and follows its restore steps, so the
/// test pins it exactly.
fn refusal_reason(estates_dir: &Path, estate: &str) -> String {
    let key_path = estates_dir.join("db.key").display().to_string();
    let dir = estates_dir.display().to_string();
    format!(
        "the estate key at {key_path} is missing, and {estate} in {dir} is an encrypted estate. \
         MOOTx01 will not make a new key: a new key cannot open estates encrypted with the old one. \
         Nothing was written. Restore db.key (32 bytes, owner-only) to {key_path} from your own copy, then start again."
    )
}

/// Assert the call refused for `estate`: the variant is `BackendUnavailable`,
/// the reason is the contract text, and no `db.key` was written.
fn assert_refused(result: Result<Vec<u8>, StorageError>, estates_dir: &Path, estate: &str) {
    match result {
        Err(StorageError::BackendUnavailable { reason }) => {
            assert_eq!(reason, refusal_reason(estates_dir, estate), "refusal reason text");
        }
        other => panic!("expected BackendUnavailable refusal naming {estate}, got {other:?}"),
    }
    assert_no_key(estates_dir);
}

/// Assert no `db.key` entry exists in `estates_dir`. `symlink_metadata` is used
/// so a dangling link at the key path also counts as present.
fn assert_no_key(estates_dir: &Path) {
    let key = estates_dir.join("db.key");
    assert!(
        std::fs::symlink_metadata(&key).is_err(),
        "a refused call must not write a key, but {key:?} exists"
    );
}

/// Write `contents` to `name` inside `dir`.
fn write(dir: &Path, name: &str, contents: &[u8]) {
    std::fs::write(dir.join(name), contents).unwrap_or_else(|e| panic!("write {name}: {e}"));
}

/// Vector 1. An `estate.json` whose top-level `encryption` member is
/// `"encrypted"` is evidence on its own. The call refuses, names `estate.json`,
/// and leaves no `db.key`.
#[test]
fn encrypted_manifest_refuses_and_writes_no_key() {
    let scratch = ScratchDir::new("ikc_manifest");
    let dir = scratch.path();
    write(dir, "estate.json", ENCRYPTED_MANIFEST.as_bytes());

    assert_refused(ensure_install_key(dir), dir, "estate.json");
}

/// The pre-mint manifest scan preserves the typed initialization refusal and
/// writes nothing. Twins Swift `loadOrCreateKeyPreservesSQLiteInitialisationRefusal`.
#[cfg(feature = "test-support")]
#[test]
fn load_or_create_key_preserves_sqlite_initialisation_refusal() {
    use persistence_kit::test_support::{with_sqlite_initialize_override, SqliteInitializeOverride};
    use std::sync::Arc;

    let scratch = ScratchDir::new("ikc_initialisation_refusal");
    let dir = scratch.path();
    write(dir, "estate.json", ENCRYPTED_MANIFEST.as_bytes());
    assert_no_key(dir);
    let seam = Arc::new(SqliteInitializeOverride::new(|| 21));
    assert_eq!(seam.initialiser_runs(), 0);

    assert_eq!(
        with_sqlite_initialize_override(Arc::clone(&seam), || ensure_install_key(dir)),
        Err(StorageError::SqliteInitializeFailed { rc: 21 })
    );
    assert_eq!(seam.initialiser_runs(), 1, "the manifest scan must reach the SQLite open");
    assert_eq!(std::fs::read(dir.join("estate.json")).expect("read the manifest"), ENCRYPTED_MANIFEST.as_bytes());
    assert_no_key(dir);

    let healthy_seam = Arc::new(SqliteInitializeOverride::new(|| 0));
    assert_refused(
        with_sqlite_initialize_override(Arc::clone(&healthy_seam), || ensure_install_key(dir)),
        dir,
        "estate.json",
    );
    assert_eq!(healthy_seam.initialiser_runs(), 1, "the healthy seam must reach the manifest open");
    assert_eq!(std::fs::read(dir.join("estate.json")).expect("read the manifest"), ENCRYPTED_MANIFEST.as_bytes());
}

/// Vector 2. A `*.sqlite` file whose first 16 bytes are not the SQLite header is
/// ciphertext. The call refuses, names `a.sqlite`, and leaves no `db.key`.
#[test]
fn encrypted_sqlite_ciphertext_refuses_and_writes_no_key() {
    let scratch = ScratchDir::new("ikc_ciphertext");
    let dir = scratch.path();
    write(dir, "a.sqlite", &ciphertext_database());

    assert_refused(ensure_install_key(dir), dir, "a.sqlite");
}

/// Vector 3. Both kinds of evidence are present. The estate named is the lowest
/// by raw name bytes: `a.sqlite` sorts before `estate.json`.
#[test]
fn lowest_named_encrypted_estate_is_the_one_reported() {
    let scratch = ScratchDir::new("ikc_lowest");
    let dir = scratch.path();
    write(dir, "estate.json", ENCRYPTED_MANIFEST.as_bytes());
    write(dir, "a.sqlite", &ciphertext_database());

    assert_refused(ensure_install_key(dir), dir, "a.sqlite");
}

/// Vector 4. A plaintext database and a manifest that records `"plaintext"` are
/// not evidence. The call mints a 32-byte key and writes it to `db.key`.
#[test]
fn plaintext_estates_mint_a_key() {
    let scratch = ScratchDir::new("ikc_plaintext");
    let dir = scratch.path();
    write(dir, "p.sqlite", &plaintext_database());
    write(dir, "estate.json", br#"{"encryption":"plaintext"}"#);

    let key = ensure_install_key(dir).expect("plaintext estates do not block the mint");
    assert_eq!(key.len(), 32, "the minted key is 32 bytes");
    let on_disk = std::fs::read(dir.join("db.key")).expect("db.key was written");
    assert_eq!(on_disk, key, "the returned key is the one on disk");
}

/// Vector 5. An estates directory that does not exist holds nothing to scan. The
/// call mints the key, creating the directory along the way.
#[test]
fn missing_estates_dir_mints_a_key() {
    let scratch = ScratchDir::new("ikc_missing_dir");
    let dir = scratch.path().join("estates");
    assert!(!dir.exists(), "precondition: the estates directory is absent");

    let key = ensure_install_key(&dir).expect("an absent directory holds no encrypted estate");
    assert_eq!(key.len(), 32, "the minted key is 32 bytes");
    let on_disk = std::fs::read(dir.join("db.key")).expect("db.key was written");
    assert_eq!(on_disk, key, "the returned key is the one on disk");
}

/// Vector 6. A valid `db.key` already exists beside an encrypted estate. The
/// key is returned as it is, and the scan never runs, so the encrypted estate
/// does not refuse.
#[test]
fn existing_key_is_returned_beside_an_encrypted_estate() {
    let scratch = ScratchDir::new("ikc_existing_key");
    let dir = scratch.path();
    let existing: Vec<u8> = (0u8..32).collect();
    write(dir, "db.key", &existing);
    write(dir, "estate.json", ENCRYPTED_MANIFEST.as_bytes());

    let key = ensure_install_key(dir).expect("an existing key is returned without the scan");
    assert_eq!(key, existing, "the existing key bytes come back unchanged");
}

/// Vector 7 (unix). The estates directory is mode 0o000, so the scan cannot list
/// it. The scan's failure is a refusal with the list error in the reason, and no
/// `db.key` is written.
///
/// The directory mode is restored by a guard before the scratch directory is
/// removed, and again before the absence check, which needs search permission.
/// When the process can still list a 0o000 directory (root), the case cannot
/// run as written and is skipped with a visible note.
#[cfg(unix)]
#[test]
fn unreadable_estates_dir_refuses_with_list_error() {
    let scratch = ScratchDir::new("ikc_unreadable");
    let dir = scratch.path().join("estates");
    std::fs::create_dir(&dir).expect("create estates dir");
    // Declared after `scratch`, so it drops first and restores the mode before
    // the scratch tree is removed.
    let _restore = RestoreMode { path: dir.clone() };

    set_mode(&dir, 0o000);
    if std::fs::read_dir(&dir).is_ok() {
        eprintln!(
            "unreadable_estates_dir_refuses_with_list_error: skipped (the process can list a 0o000 directory, as root can)"
        );
        return;
    }

    match ensure_install_key(&dir) {
        Err(StorageError::BackendUnavailable { reason }) => {
            assert!(
                reason.contains("list the key directory"),
                "the reason must name the failed listing, got: {reason}"
            );
        }
        other => panic!("expected BackendUnavailable from a failed scan, got {other:?}"),
    }

    // The absence check needs search permission on the directory, so restore it first.
    set_mode(&dir, 0o755);
    assert_no_key(&dir);
}

/// Put a directory's permission bits back to `0o755` when dropped, so the
/// scratch directory can be removed.
#[cfg(unix)]
struct RestoreMode {
    path: std::path::PathBuf,
}

#[cfg(unix)]
impl Drop for RestoreMode {
    fn drop(&mut self) {
        set_mode(&self.path, 0o755);
    }
}

/// Set the permission bits of `path` to `mode`.
#[cfg(unix)]
fn set_mode(path: &Path, mode: u32) {
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode))
        .unwrap_or_else(|e| panic!("chmod {mode:o} {path:?}: {e}"));
}
