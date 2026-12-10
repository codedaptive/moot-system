//! `create_key_file_atomic`: the create-new, owner-only write of the install key file.

use std::path::Path;

use crate::{StorageError, StorageResult};

/// Write `data` to `path` using O_CREAT|O_EXCL (create-new, no-follow) with
/// mode 0600 on Unix, and through `estate_encryption::create_new_owner_only`
/// (owner-only access list at creation) elsewhere. Fails if a file or symlink
/// already exists at `path`.
pub(super) fn create_key_file_atomic(path: &Path, data: &[u8]) -> StorageResult<()> {
    use std::io::Write as _;

    // Both branches create only a new file (an existing entry is refused):
    // Unix sets mode 0600 at open; elsewhere the helper sets an owner-only
    // access list at creation, or refuses.
    #[cfg(unix)]
    let file = {
        use std::os::unix::fs::OpenOptionsExt as _;
        std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            // Mode is applied at open time via the kernel's open(2) mode
            // argument — the inode gets 0600 before any data is written.
            .mode(0o600)
            .open(path)
    };
    #[cfg(not(unix))]
    let file = estate_encryption::create_new_owner_only(path);

    let mut file = file.map_err(|e| StorageError::BackendError {
        underlying: format!("install key: atomic create {path:?}: {e}"),
    })?;
    file.write_all(data).map_err(|e| StorageError::BackendError {
        underlying: format!("install key: write {path:?}: {e}"),
    })
}
