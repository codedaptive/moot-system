//! Creating the key backup folder (K-5), with the folder's create injected so
//! the tests can fail it on any host.

use crate::{check_backup_folder, MigrationError, MigrationResult};
use std::io;
use std::path::Path;

/// The body of `ensure_backup_folder`: validate the backup folder
/// (`check_backup_folder`), creating it when absent. Its parents are created
/// with the default access; the folder itself with `create_dir(folder)`, which
/// must not be recursive and must fail on an entry already at the name
/// (production: `owner_only_file::create_owner_only_dir`, at 0700 on unix and
/// with an owner-only access list on Windows), so a folder that appears
/// between the check and the create fails the call rather than being adopted
/// unchecked. On unix the folder is then pinned to exactly 0700 (`chmod`),
/// since the umask can clear owner bits from the mode given at creation.
///
/// Failures are `InstallKeyUnavailable` at the folder: `create the parent of
/// the key backup folder: <e>`, `create the key backup folder: <e>` (the
/// create's error as it is) or `chmod 700 the key backup folder: <e>`.
///
/// `create_dir` takes the folder's own lifetime, not any lifetime, so a
/// generic function such as `std::fs::create_dir` can be passed as it is.
///
/// Public at the crate root only under the test-only `test-seams` feature, for tests.
pub fn ensure_backup_folder_with<'p>(
    folder: &'p Path,
    create_dir: impl FnOnce(&'p Path) -> io::Result<()>,
) -> MigrationResult<()> {
    if check_backup_folder(folder)? {
        return Ok(());
    }
    let unavailable = |step: &str, e: io::Error| MigrationError::InstallKeyUnavailable {
        path: folder.display().to_string(),
        detail: format!("{step} the key backup folder: {e}"),
    };
    if let Some(parent) = folder.parent() {
        std::fs::create_dir_all(parent).map_err(|e| unavailable("create the parent of", e))?;
    }
    create_dir(folder).map_err(|e| unavailable("create", e))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;
        std::fs::set_permissions(folder, std::fs::Permissions::from_mode(0o700))
            .map_err(|e| unavailable("chmod 700", e))?;
    }
    Ok(())
}
