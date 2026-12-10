//! Removes the install key of a directory, then its backup record.

use crate::{
    backup_record_location, classify_key_path, first_entry_other_than_key, fnv1a64_hex,
    install_key_path, install_key_phrase, list_backup_temps, path_occupied, read_backup_record,
    remove_backup_record, standardized_directory, unlink_backup_temps, BackupRecord,
    InstallKeyBackup, KeyPathEntry, MigrationError, MigrationResult,
};
use std::path::Path;

/// Remove the install key for `directory`, then its backup record (R-33).
///
/// This is K-2's removal exception (R-33), beside explicit repair under R-79
/// and R-200. Removal applies only when the estate itself goes: the elevated
/// `db delete`, and `db create`'s `fail_closed`
/// cleanup of a directory and key it created in the same command. The caller
/// removes the estate's files FIRST; this call comes after. A key outlives
/// nothing it protects, and a stale record left behind would make the next
/// estate created at the same path fail with `InstallKeyBackupMismatch`.
///
/// A key belongs to a directory, and one directory may hold several estates
/// under one key (moot-mgr keys its whole estates directory). So the library
/// enforces "after the estate's files are gone" itself (R-45): while the key
/// directory holds any entry other than `db.key`, WAL and journal files
/// included, the call is `InstallKeyDirectoryInUse` naming the lowest such
/// entry by raw name bytes, and nothing is removed. A `.db.key.create-*` or
/// `.db.key.repair-*` temp that a crash left in the key directory is such an
/// entry: it is reported, not swept, and deleting it by hand clears the refusal.
///
/// Every check runs before anything is deleted, so a refusal removes nothing.
/// Listing the backup folder for this directory's staging temps, and inspecting
/// each one with `lstat`, are among the checks; the temps themselves are deleted
/// last, after the key file and the record. A temp that is a regular file is
/// swept (a hard link to the record is regular). One that is anything else (a
/// directory, a symlink, a fifo) is not something this library wrote, and is
/// refused. The checks run in the order of the table's rows:
///
/// | key path               | backup record              | result                                  |
/// |------------------------|----------------------------|-----------------------------------------|
/// | link / directory / other | any                      | `InstallKeyPathOccupied`, nothing removed |
/// | directory holds another entry | any                 | `InstallKeyDirectoryInUse`, nothing removed |
/// | directory cannot be listed | any                    | `InstallKeyUnavailable` naming the directory, nothing removed |
/// | directory path cannot be standardized | any         | the standardization error, nothing removed |
/// | any                    | cannot be inspected or read, not a regular file, or shorter than a key | `InstallKeyUnavailable` naming the record, nothing removed |
/// | any                    | backup folder exists and cannot be listed for staging temps | `InstallKeyUnavailable` naming the record, nothing removed |
/// | any                    | a staging temp is not a regular file, or cannot be inspected | `InstallKeyUnavailable` naming that temp, nothing removed |
/// | regular (any content) or absent | this directory's, or absent | key file deleted, then the record, then this directory's staging temps |
/// | regular or absent      | another directory's        | key file deleted; the record is left; this directory's staging temps are deleted |
///
/// A record that belongs to another directory (an FNV name collision) holds
/// THAT directory's key and is never removed. A backup folder that other users
/// can reach is the same loud `InstallKeyUnavailable` as on load. Calling this
/// when neither the key nor the record exists succeeds, deletes only this
/// directory's staging temps if any are there, and creates nothing.
///
/// The key file is deleted before the record, as R-33 orders, and the staging
/// temps are deleted after the record. The temps are listed with the other
/// checks, so a backup folder that cannot be listed refuses before anything is
/// deleted. If the record deletion fails, the error names the record, and the
/// key file is already gone. If a temp cannot be deleted, the error names the
/// record location; the key file and the record are already gone, and the temps
/// not yet deleted stay in the folder. Deleting them by hand completes the
/// deletion.
pub fn remove_install_key(directory: &Path, backup: &InstallKeyBackup) -> MigrationResult<()> {
    let path = install_key_path(directory);

    // Checks, in SPEC § 8.6a order: the key path, the key directory listing,
    // the record, then the backup folder listing and temp inspection. K-3 holds
    // here too: anything but a regular file at the key path is not a key this
    // library wrote, so it is reported and left alone.
    let key_present = match classify_key_path(&path) {
        Ok(KeyPathEntry::Occupied(kind)) => return Err(path_occupied(&path, kind)),
        Ok(KeyPathEntry::Absent) => false,
        Ok(KeyPathEntry::Regular) => true,
        Err(e) => {
            return Err(MigrationError::InstallKeyUnavailable {
                path: path.display().to_string(),
                detail: format!("inspect: {e}"),
            })
        }
    };
    // R-45: the key belongs to its directory, which may hold other estates.
    // Anything there but the key itself (an estate, its -wal or -journal, a
    // dotfile, a subdirectory) means the key still protects something.
    if let Some(entry) = first_entry_other_than_key(directory)? {
        return Err(MigrationError::InstallKeyDirectoryInUse {
            path: path.display().to_string(),
            entry,
        });
    }
    // The record is located only now, so a path that cannot be standardized
    // (not UTF-8, or relative with no working directory) is reported after
    // the key path and the listing.
    let directory_path = standardized_directory(directory)?;
    let record_name = fnv1a64_hex(directory_path.as_bytes());
    let location = backup_record_location(backup, &record_name);
    let remove_record = match read_backup_record(backup, &record_name, &directory_path)? {
        BackupRecord::Absent => false,
        BackupRecord::Present(_) => true,
        // Another directory's record: its owner still needs it.
        BackupRecord::Unusable(detail) if detail == install_key_phrase::RECORD_FOREIGN => false,
        // Unreadable, not regular, or truncated: whose record it is cannot be
        // confirmed, so it is not removed, and neither is the key.
        BackupRecord::Unusable(detail) => {
            return Err(MigrationError::InstallKeyUnavailable { path: location, detail })
        }
    };
    // The staging temps of this directory's record are listed and inspected with
    // the other checks, so a backup folder that cannot be listed, or a temp name
    // that holds something other than a regular file, refuses before anything is
    // deleted. They are unlinked last, below.
    let temps = list_backup_temps(backup, &record_name)?;

    // Deletions: the key file first, then the record. An entry that vanished
    // since the checks is already removed, which is the outcome asked for.
    if key_present {
        match std::fs::remove_file(&path) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => {
                return Err(MigrationError::InstallKeyUnavailable {
                    path: path.display().to_string(),
                    detail: format!("remove the key file: {e}"),
                })
            }
        }
    }
    if remove_record {
        remove_backup_record(backup, &record_name)
            .map_err(|detail| MigrationError::InstallKeyUnavailable { path: location, detail })?;
    }
    // Last: the staging temps listed in the check phase. A temp is left only
    // when a record write stops before the temp is deleted (see
    // `create_backup_temp`), so the unlinks run whether or not a record was deleted.
    unlink_backup_temps(temps).map_err(|detail| MigrationError::InstallKeyUnavailable {
        path: backup_record_location(backup, &record_name),
        detail,
    })?;
    Ok(())
}
