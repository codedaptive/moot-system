//! The lstat of a database path, refusing a symlink.

use super::*;

/// `lstat` the final component of an estate path and refuse a symbolic link
/// there (I-29). The inner result is the `lstat` itself, so each caller decides
/// what a missing or unreadable entry means; only the symlink refusal is an
/// outer error.
///
/// The symlink-following `is_file()` would silently accept a symlink whose
/// target is a regular file; `is_symlink()` on the `lstat` record is the
/// no-follow check (security boundary).
pub(crate) fn lstat_refusing_symlink(path: &str) -> StorageResult<std::io::Result<std::fs::Metadata>> {
    let lstat = std::path::Path::new(path).symlink_metadata();
    if let Ok(meta) = &lstat {
        if meta.file_type().is_symlink() {
            return Err(StorageError::BackendError {
                underlying: format!(
                    "sqlite open: refusing to open {:?} — path is a symbolic \
                     link. Pre-planted symlinks are a security risk.",
                    path
                ),
            });
        }
    }
    Ok(lstat)
}
