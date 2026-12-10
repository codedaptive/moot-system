//! `decide_admission_key`: how the admission open keys a file, load-only.

use std::path::Path;

use super::{estate_encryption_error, install_key_path, install_key_path_occupied, FileKeyDecision};
use crate::{StorageError, StorageResult};

/// Decide how the admission open keys the file at `db_path`, already
/// classified as `state` (PERSISTENCEKIT_SPEC B-35, B-12). The same arms as
/// `decide_file_key`, LOAD-ONLY: nothing is written beside the file.
///
/// - `Plaintext`: open plaintext, pending when a key is configured or
///   something is at the install key path (`install_key_path_occupied`).
/// - `Absent` / `Empty`: the configured key; else the install key, read with
///   `read_install_key_load_only`, when something is at the install key path;
///   else plaintext.
/// - `Ciphertext`: the configured key, else the install key read with
///   `read_install_key_load_only`.
///
/// The install key is read with EstateEncryption's `read_install_key`, which
/// never creates, mints or restores `db.key` and never reads or writes a backup
/// record; `load_install_key` (which can write both) is never called. The R-55
/// and R-93 guards are not run here: the admission open runs them before it
/// classifies the file.
pub(crate) fn decide_admission_key(
    db_path: &Path,
    configured_key: Option<&[u8]>,
    state: estate_encryption::EstateFileState,
) -> StorageResult<FileKeyDecision> {
    let directory = match db_path.parent() {
        Some(p) if !p.as_os_str().is_empty() => p,
        _ => Path::new("."),
    };
    match state {
        estate_encryption::EstateFileState::Plaintext => Ok(FileKeyDecision::Plaintext {
            pending: configured_key.is_some() || install_key_path_occupied(directory),
        }),
        estate_encryption::EstateFileState::Absent | estate_encryption::EstateFileState::Empty => {
            match configured_key {
                Some(key) => Ok(FileKeyDecision::Keyed(key.to_vec())),
                None if install_key_path_occupied(directory) => {
                    Ok(FileKeyDecision::Keyed(read_install_key_load_only(directory)?))
                }
                None => Ok(FileKeyDecision::Plaintext { pending: false }),
            }
        }
        estate_encryption::EstateFileState::Ciphertext => match configured_key {
            Some(key) => Ok(FileKeyDecision::Keyed(key.to_vec())),
            None => Ok(FileKeyDecision::Keyed(read_install_key_load_only(directory)?)),
        },
    }
}

/// Read `<directory>/db.key` without writing anything, for the admission open.
///
/// A key that cannot be read (absent, unreadable, the wrong length, or a link,
/// directory or other entry at the key path) is `BackendUnavailable`: the
/// reason names the key path, carries EstateEncryption's text, and says that
/// the admission open never restores or mints a key. A process-wide SQLite
/// initialization refusal stays `SqliteInitializeFailed` (R-272).
fn read_install_key_load_only(directory: &Path) -> StorageResult<Vec<u8>> {
    estate_encryption::read_install_key(directory).map_err(|e| match e {
        init @ estate_encryption::MigrationError::SqliteInitializeFailed { .. } => estate_encryption_error(init),
        other => StorageError::BackendUnavailable {
            reason: format!(
                "the install key at {} cannot be read for the admission open: {other}. \
                 The admission open never restores or mints a key; the ordinary open or \
                 `mootx01 upgrade` restores it from the backup record.",
                install_key_path(directory).display()
            ),
        },
    })
}
