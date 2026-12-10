//! Lists the staging temps of a backup record, deleting nothing.

use crate::{
    backup_record_location, install_key_phrase, is_backup_temp_name, InstallKeyBackup,
    MigrationError, MigrationResult,
};
use std::path::PathBuf;

/// List the staging temps of `record_name` in the backup folder: an entry named
/// `.<record_name>.<16 lowercase hex>.tmp`, the name `create_backup_temp` gives a
/// temp. This is a check, and deletes nothing. `remove_install_key` lists before
/// its first deletion, so a folder that cannot be listed, or a temp name that
/// holds something this library did not write, refuses with the key and the
/// record still in place, and the returned paths are unlinked last with
/// `unlink_backup_temps`. A folder that does not exist holds no temp, and nothing
/// is created. Another directory's temp, and a name that differs in case, length
/// or suffix, is not returned. The name is this directory's record name, so a
/// temp of a colliding directory carries the same name and is returned with it.
/// The registry form has no folder, so it has no temps.
///
/// Each matching name is inspected with `lstat`, which never follows a link, and
/// only a regular file is returned. A hard link to the record is regular and is
/// returned (a crash between the link and the temp's unlink leaves exactly that):
/// unlinking it removes one name and leaves the record's other name. A name that
/// vanished since the listing is skipped. Anything else (a directory, a symlink
/// dangling or not, a fifo) is `InstallKeyUnavailable` naming that temp's full
/// path with `STAGING_TEMP_NOT_REGULAR`: the library only writes a regular file
/// there, and `unlink_backup_temps` would otherwise delete an entry it did not
/// write, or fail on a directory only after the key file and the record were
/// already gone. An `lstat` that fails otherwise is `InstallKeyUnavailable`
/// naming the temp too. A listing failure names the record location, as the
/// removal's other failures do.
pub(crate) fn list_backup_temps(
    backup: &InstallKeyBackup,
    record_name: &str,
) -> MigrationResult<Vec<PathBuf>> {
    let folder = match backup {
        InstallKeyBackup::Directory(folder) => folder,
        // The registry form has no folder, so it has no temps.
        #[cfg(windows)]
        InstallKeyBackup::Registry { .. } => return Ok(Vec::new()),
    };
    let listing_failed = |e: std::io::Error| MigrationError::InstallKeyUnavailable {
        path: backup_record_location(backup, record_name),
        detail: format!("remove the key backup: {e}"),
    };
    let entries = match std::fs::read_dir(folder) {
        Ok(entries) => entries,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(e) => return Err(listing_failed(e)),
    };
    // The whole list is built before anything is unlinked, so a listing failure
    // part-way through leaves every temp in place.
    let mut temps = Vec::new();
    for entry in entries {
        let entry = entry.map_err(listing_failed)?;
        if !is_backup_temp_name(entry.file_name().as_encoded_bytes(), record_name) {
            continue;
        }
        let temp = entry.path();
        match std::fs::symlink_metadata(&temp) {
            Ok(meta) if meta.file_type().is_file() => temps.push(temp),
            Ok(_) => {
                return Err(MigrationError::InstallKeyUnavailable {
                    path: temp.display().to_string(),
                    detail: install_key_phrase::STAGING_TEMP_NOT_REGULAR.to_string(),
                })
            }
            // Gone since the listing: there is nothing left to sweep.
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => {
                return Err(MigrationError::InstallKeyUnavailable {
                    path: temp.display().to_string(),
                    detail: install_key_phrase::staging_temp_uninspectable(e),
                })
            }
        }
    }
    Ok(temps)
}
