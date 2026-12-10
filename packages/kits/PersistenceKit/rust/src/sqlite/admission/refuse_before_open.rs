use std::path::Path;

use crate::sqlite::lstat_refusing_symlink;
use crate::{EstateConfiguration, StorageResult};

/// The read-only guards admission runs on the real path before anything is
/// opened, in this order: the configured whole-file key's form, the
/// symlink refusal on the final component (I-29), R-55 (a zero-length file with
/// other links), and the R-93 pre-encryption orphan guard.
pub(super) fn refuse_before_open(config: &EstateConfiguration, path: &str) -> StorageResult<()> {
    crate::encryption::raw_key_hex_literal(config.encryption_config.full_database_key_hex()?.as_deref())?;
    // Only a link is refused here; what an absent or unreadable entry means is
    // each caller's own `lstat` step.
    let _ = lstat_refusing_symlink(path)?;
    let file = Path::new(path);
    crate::encryption::refuse_empty_file_with_other_links(file)?;
    crate::encryption::refuse_pre_encryption_orphan(file)
}
