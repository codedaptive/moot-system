//! `InstallKeyBackup::platform_default`, the backup location the product uses.

use crate::{InstallKeyBackup, MigrationResult};
#[cfg(windows)]
use crate::INSTALL_KEY_BACKUP_REGISTRY_SUBKEY;
#[cfg(not(windows))]
use crate::platform_default_from_home;

impl InstallKeyBackup {
    /// The backup location the product uses: the registry on Windows,
    /// `$HOME/.mootx01-key-backup` everywhere else.
    ///
    /// A missing or empty `HOME` is a loud `InstallKeyUnavailable` (K-9):
    /// guessing a fallback folder would put the only backup somewhere the user
    /// will never look for it. A relative `HOME` is refused the same way, naming
    /// the value: the folder would resolve against the current directory, so the
    /// backup would move with the shell. See `platform_default_from_home`.
    pub fn platform_default() -> MigrationResult<InstallKeyBackup> {
        #[cfg(windows)]
        {
            Ok(InstallKeyBackup::Registry {
                subkey: INSTALL_KEY_BACKUP_REGISTRY_SUBKEY.to_string(),
            })
        }
        #[cfg(not(windows))]
        {
            platform_default_from_home(std::env::var_os("HOME"))
        }
    }
}
