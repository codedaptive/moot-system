//! The registry subkey of the install key backup on Windows.

/// Registry subkey under `HKEY_CURRENT_USER` holding the backup records on
/// Windows (K-5, the registry form). One `REG_BINARY` value per key directory.
pub const INSTALL_KEY_BACKUP_REGISTRY_SUBKEY: &str = r"Software\MOOTx01\InstallKeyBackup";
