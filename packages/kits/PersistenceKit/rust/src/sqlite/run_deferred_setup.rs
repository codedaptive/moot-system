//! The connection setup that runs after keying.

use super::*;

/// The connection setup that writes the file: `journal_mode=WAL` writes page 1
/// (header bytes 18-19 become `02 02`), then `synchronous`, `journal_size_limit`
/// (`JOURNAL_SIZE_LIMIT_BYTES`), `foreign_keys` and `mmap_size`. The ordinary
/// constructor runs it at open; the admission open defers it to `activate`.
pub(super) fn run_deferred_setup(conn: &Connection) -> StorageResult<()> {
    conn.execute_batch(&format!(
        "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA journal_size_limit={JOURNAL_SIZE_LIMIT_BYTES}; PRAGMA foreign_keys=ON; PRAGMA mmap_size=2147483648;"
    ))
    .map_err(|e| StorageError::BackendError {
        underlying: format!("sqlite pragmas: {e}"),
    })
}
