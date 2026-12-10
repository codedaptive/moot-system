//! `decide_file_key`: how an ordinary open keys the SQLite file at a path, and the key loads it makes.

use std::path::Path;

use super::{
    estate_encryption_error, install_key_path_occupied, load_install_key,
    refuse_empty_file_with_other_links, refuse_pre_encryption_orphan, FileKeyDecision,
    InstallKeyBackup,
};
use crate::StorageResult;

/// Decide how to key the SQLite file at `db_path`, already classified as
/// `state` by `estate_file_state_through` (rulings R-32, R-38, R-55, R-93,
/// R-123). It classifies nothing itself, so it opens no descriptor on the file:
///
/// - `Plaintext` (the 16-byte plaintext header): open plaintext. Pending when
///   a key is configured or something is at the install key path
///   (`install_key_path_occupied`). The key is
///   not loaded: a plaintext file needs none, and `mootx01 upgrade` loads it.
///   The orphan guard does not run on this arm: a plaintext file is never
///   zero bytes, so the guard would pass.
/// - `Absent` (no file): the pre-encryption orphan guard runs first
///   (ESTATEENCRYPTION § 4.1, R-93). When `<path>.pre-encryption` holds an estate
///   and the estate file is gone, this refuses with the guard's text, before any
///   key is loaded or any file is created. Otherwise it is a new database, keyed
///   as below.
/// - `Empty` (a zero-length file: a new database): the guard runs first, as for
///   `Absent` (R-123). A zero-length file beside an aside that holds an estate is
///   refused with the guard's text before any key is loaded or any byte is
///   written: a zero-length file is what a new database looks like, and the aside
///   holds the only copy of the estate. Otherwise the file is keyed with the
///   configured key, else with the install key when something is at the install
///   key path (`install_key_path_occupied`), else plaintext.
/// - `Ciphertext` (anything else): the R-55 refusal runs first, then the guard
///   (R-123), then the file is keyed with the configured key, else with the
///   install key from `load_install_key`, which restores a missing or damaged
///   key file from the backup record and never creates a key. The guard passes
///   at once on a non-empty file, so for an estate with content it costs one
///   `lstat`. A zero-length file classifies here when a `-wal` or `-journal`
///   sibling holds data or the `Empty` identity checks fail; the guard refuses
///   it beside an aside, as it refuses an `Empty` file. A zero-length file with
///   other hard links is refused by R-55 before the guard runs and before any key
///   is applied, so no key is written into an inode another name reaches.
///
/// `configured_key` is the configuration's FullDatabase key, `None` when the
/// caller left the choice to the file. `backup` is the backup location for
/// `load_install_key`; `None` means `InstallKeyBackup::platform_default()`,
/// resolved only when a key is actually loaded. A failed load is final: its
/// text is the fix-it message and is returned as given (EstateEncryption
/// Caller duty 2).
pub(crate) fn decide_file_key(
    db_path: &Path,
    state: estate_encryption::EstateFileState,
    configured_key: Option<&[u8]>,
    backup: Option<&InstallKeyBackup>,
) -> StorageResult<FileKeyDecision> {
    let directory = match db_path.parent() {
        Some(p) if !p.as_os_str().is_empty() => p,
        _ => Path::new("."),
    };
    match state {
        estate_encryption::EstateFileState::Plaintext => Ok(FileKeyDecision::Plaintext {
            pending: configured_key.is_some() || install_key_path_occupied(directory),
        }),
        // A zero-length file is a new database, the same state as an absent name,
        // so both take the guard before any key is loaded (R-93, R-123). An aside
        // beside either one holds the only copy of an estate.
        estate_encryption::EstateFileState::Absent | estate_encryption::EstateFileState::Empty => {
            refuse_pre_encryption_orphan(db_path)?;
            new_database_key(directory, configured_key, backup)
        }
        estate_encryption::EstateFileState::Ciphertext => {
            // R-55 keeps precedence: a zero-length file with other links is refused
            // here, before the guard and before any key is applied.
            refuse_empty_file_with_other_links(db_path)?;
            // The guard passes at once on a non-empty file (one lstat). It refuses a
            // zero-length file beside an aside, which classifies here when a `-wal`
            // or `-journal` sibling holds data or the `Empty` identity checks fail
            // (R-123).
            refuse_pre_encryption_orphan(db_path)?;
            match configured_key {
                Some(key) => Ok(FileKeyDecision::Keyed(key.to_vec())),
                None => Ok(FileKeyDecision::Keyed(load_key(directory, backup)?)),
            }
        }
    }
}

/// The key for a new database file: the configured key, else the install key
/// when something is at the install key path (`install_key_path_occupied`),
/// else no key (plaintext). Shared
/// by the `Absent` and `Empty` arms of `decide_file_key`, which both run the
/// pre-encryption orphan guard first (R-93, R-123), so a caller reaches this
/// only when the guard has passed.
fn new_database_key(
    directory: &Path,
    configured_key: Option<&[u8]>,
    backup: Option<&InstallKeyBackup>,
) -> StorageResult<FileKeyDecision> {
    if let Some(key) = configured_key {
        Ok(FileKeyDecision::Keyed(key.to_vec()))
    } else if install_key_path_occupied(directory) {
        Ok(FileKeyDecision::Keyed(load_key(directory, backup)?))
    } else {
        Ok(FileKeyDecision::Plaintext { pending: false })
    }
}

/// Load the install key for `directory` through EstateEncryption, with the
/// given backup location or the platform default.
fn load_key(directory: &Path, backup: Option<&InstallKeyBackup>) -> StorageResult<Vec<u8>> {
    let resolved;
    let backup = match backup {
        Some(b) => b,
        None => {
            resolved = InstallKeyBackup::platform_default().map_err(estate_encryption_error)?;
            &resolved
        }
    };
    load_install_key(directory, backup).map(|loaded| loaded.key).map_err(estate_encryption_error)
}
