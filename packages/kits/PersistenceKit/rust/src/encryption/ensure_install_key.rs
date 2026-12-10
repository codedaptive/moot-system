//! `ensure_install_key`: the shared per-install SQLCipher whole-file key, read or minted at startup.

use aes_gcm::{
    aead::{KeyInit, OsRng},
    Aes256Gcm,
};
use std::path::Path;

use super::create_key_file_atomic::create_key_file_atomic;
use super::{install_key_scan_error, INSTALL_KEY_FILE};
use crate::{StorageError, StorageResult};

/// The whole-file key length in bytes (AES-256).
const INSTALL_KEY_LEN: usize = 32;

/// Return the per-install whole-file key at `<estates_dir>/db.key`.
///
/// A readable `db.key` of the right length is returned without reading the
/// directory. A `db.key` of the wrong length is an error.
///
/// When the read fails, for any reason (the file is absent, or it is present
/// but cannot be read), no key is minted until the directory has been scanned
/// for an encrypted estate (ruling R-78). A new key cannot open an estate
/// encrypted with the old one, so a key minted beside such an estate would
/// strand it. The scan is EstateEncryption's published `encrypted_estate_in`,
/// not a copy of it. Then:
///
/// * An encrypted estate is found: `BackendUnavailable`, naming the estate. No
///   key is written.
/// * The directory cannot be listed: `BackendUnavailable`, carrying the listing
///   error. No key is written. An unlistable directory is not read as empty.
/// * The scan's SQLite initialization is refused: `SqliteInitializeFailed`,
///   carrying the recorded return code (R-272). No key is written. Every other
///   scan error remains `BackendUnavailable`, carrying its text.
/// * No encrypted estate, or the directory does not exist: 32 random bytes are
///   minted, written to `db.key`, and returned. An existing entry at that path
///   is an error and is not overwritten.
///
/// Each resident service calls this once at startup against the estates
/// directory it manages. Because both services resolve the same estates
/// directory, they create/read the same key file and therefore open every
/// estate with the same SQLCipher key. After this runs, `SqliteStorage::new`
/// keys every new and every encrypted estate in the directory through
/// `load_install_key`; a plaintext estate opens plaintext with the encryption
/// pending (ruling R-32). It keeps no backup record: the first keyed open
/// writes one. It creates a key, so it belongs to the resident services'
/// startup, not to an open path (R-12 K-4), which loads with
/// `load_install_key`.
pub fn ensure_install_key(estates_dir: &Path) -> StorageResult<Vec<u8>> {
    load_or_create_install_key(estates_dir)
}

/// Read `<estates_dir>/db.key`, or mint it when the read fails and this
/// function's own scan (`estate_encryption::encrypted_estate_in`) finds no
/// encrypted estate in `estates_dir` (R-78).
///
/// # Security properties
///
/// The key file is created ATOMICALLY with owner-only permissions at open
/// time (0o600 on Unix, an owner-only access list on Windows). There is no
/// window where the file exists world/group-readable:
///
/// * On Unix: `OpenOptions::create_new(true).mode(0o600)` translates to
///   `open(O_CREAT | O_EXCL | O_WRONLY, 0600)`. `O_EXCL` means the kernel
///   sets the mode in the inode before the directory entry is visible — no
///   intermediate readable state. `O_EXCL` also refuses to follow a symlink
///   at the target path, blocking a pre-planted symlink attack.
/// * On Windows: `estate_encryption::create_new_owner_only` creates the file
///   new with an owner-only access list (only the writing user, inheritance
///   off) set at creation. If the list cannot be set the create fails; there
///   is no fallback. Other non-Unix targets refuse.
///
/// A key file of the wrong length is treated as tampered/corrupt: we fail
/// loud rather than silently regenerate (regeneration would orphan every
/// existing encrypted estate by rendering their ciphertexts permanently
/// undecryptable).
fn load_or_create_install_key(estates_dir: &Path) -> StorageResult<Vec<u8>> {
    let key_path = estates_dir.join(INSTALL_KEY_FILE);
    if let Ok(bytes) = std::fs::read(&key_path) {
        if bytes.len() == INSTALL_KEY_LEN {
            return Ok(bytes);
        }
        return Err(StorageError::BackendError {
            underlying: format!(
                "install key at {key_path:?} is {} bytes, expected {INSTALL_KEY_LEN}",
                bytes.len()
            ),
        });
    }
    // The read failed, for any reason. Scan before creating anything, so a key
    // is never minted beside an encrypted estate (R-78). A scan that cannot
    // list the directory refuses as well.
    match estate_encryption::encrypted_estate_in(estates_dir) {
        Ok(None) => {}
        Ok(Some(estate)) => {
            return Err(StorageError::BackendUnavailable {
                reason: encrypted_estate_refusal(&key_path, estates_dir, &estate),
            });
        }
        Err(e) => return Err(install_key_scan_error(e)),
    }
    if let Some(parent) = key_path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent).map_err(|e| StorageError::BackendError {
                underlying: format!("install key: create dir {parent:?}: {e}"),
            })?;
        }
    }
    let key = Aes256Gcm::generate_key(OsRng).to_vec();
    // Atomic create: O_CREAT | O_EXCL with mode 0600 on Unix. Permissions are set
    // at inode creation, before the directory entry is visible, so the file is
    // never group- or world-readable, and a pre-planted symlink at the key path
    // is not followed.
    create_key_file_atomic(&key_path, &key)?;
    Ok(key)
}

/// The refusal for an encrypted estate found beside a missing `db.key` (ruling
/// R-78). Its shape matches KeychainKeyStore's Swift fix-it: it names the key
/// path, the estate and the directory, says nothing was written, and gives the
/// restore step. The operator follows these words, so they live in this one
/// place and are not reworded at a call site.
fn encrypted_estate_refusal(key_path: &Path, estates_dir: &Path, estate: &str) -> String {
    format!(
        "the estate key at {} is missing, and {estate} in {} is an encrypted estate. \
         MOOTx01 will not make a new key: a new key cannot open estates encrypted with the old one. \
         Nothing was written. Restore db.key (32 bytes, owner-only) to {} from your own copy, then start again.",
        key_path.display(),
        estates_dir.display(),
        key_path.display(),
    )
}
