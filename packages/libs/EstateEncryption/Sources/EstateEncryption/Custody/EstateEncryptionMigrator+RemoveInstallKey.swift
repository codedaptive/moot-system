import Foundation

#if MOOTX01_HARNESS_KEYFILE
extension EstateEncryptionMigrator {
    /// Remove the install key for `directory`, then its backup record (R-33).
    ///
    /// The removal exception to K-2, beside `repairInstallKey` (ruling R-79 and
    /// ruling R-200), and only when the estate itself goes: the elevated
    /// `db delete`, and `db create`'s `fail_closed` cleanup of a
    /// directory and key it created in the same command. The caller removes
    /// the estate's files FIRST. A key outlives nothing it protects, and a
    /// stale record would make the next estate created at the same path fail
    /// with `installKeyBackupMismatch`.
    ///
    /// A key belongs to a directory, and one directory may hold several
    /// estates under one key (moot-mgr keys its whole estates directory). So
    /// the library enforces "after the estate's files are gone" itself
    /// (R-45): while the key directory holds any entry other than `db.key`,
    /// WAL and journal files included, the call is
    /// `installKeyDirectoryInUse` naming the lowest such entry by UTF-8
    /// bytes, and nothing is removed.
    ///
    /// Every check runs before anything is deleted, so a refusal removes
    /// nothing. The checks run in the order of the table's rows:
    ///
    /// | key path                 | backup record            | result |
    /// |--------------------------|--------------------------|--------|
    /// | link / directory / other | any                      | `installKeyPathOccupied`, nothing removed |
    /// | directory holds another entry | any                 | `installKeyDirectoryInUse`, nothing removed |
    /// | any                      | cannot be inspected or read, not a regular file, or shorter than a key | `installKeyUnavailable` naming the record, nothing removed |
    /// | any                      | backup folder exists and cannot be listed for staging temps | `installKeyUnavailable` naming the record, nothing removed |
    /// | any                      | a staging temp of this directory is not a regular file, or cannot be inspected | `installKeyUnavailable` naming that temp, nothing removed |
    /// | regular or absent        | this directory's, or absent | key file deleted, then the record, then this directory's staging temps |
    /// | regular or absent        | another directory's      | key file deleted; the record is left; this directory's staging temps are deleted |
    ///
    /// Another directory's record (an FNV name collision) holds that
    /// directory's key and is never deleted. A backup folder that group or
    /// other can reach is the same loud `installKeyUnavailable` as on load.
    /// With no key, no record and no staging temp of this directory present,
    /// the call succeeds and creates nothing. Listing the backup folder for
    /// staging temps is one of the checks: an absent folder is success, and a
    /// folder that cannot be listed refuses before anything is deleted. Each
    /// name listed is then inspected without following it: a regular file is
    /// kept, a name that vanished is skipped, and any other entry (a directory,
    /// a link, a fifo) refuses the removal naming that temp, before anything is
    /// deleted. The temps are deleted last, after the key file and the record:
    /// each entry named exactly `.<record>.<16 lowercase hex>.tmp` from the
    /// listing. A colliding directory's temp carries the same record name, so it
    /// is deleted too. An error in a deletion names the record location; temps
    /// not yet deleted stay in the folder, and deleting them by hand completes
    /// the deletion.
    public static func removeInstallKey(
        inDirectory directory: URL, backup: InstallKeyBackup
    ) throws {
        let url = installKeyURL(inDirectory: directory)
        // Checks. K-3 holds here too: anything but a regular file at the key
        // path is not a key this library wrote.
        let kind = try classifyKeyPath(url)
        if case .occupied(let occupant) = kind {
            throw MigrationError.installKeyPathOccupied(path: url.path, kind: occupant)
        }
        // R-45: the key belongs to its directory, which may hold other
        // estates. Anything there but the key itself (an estate, its -wal or
        // -journal, a dotfile, a subdirectory) means the key still protects
        // something. A stale `.db.key.create-*` or `.db.key.repair-*` temp, left
        // by a crash or by a cleanup unlink that failed, counts too: it is
        // reported here, never swept, and deleting it by hand clears the refusal.
        if let entry = try firstEntryOtherThanKey(in: directory) {
            throw MigrationError.installKeyDirectoryInUse(path: url.path, entry: entry)
        }
        let record = try readBackupRecord(for: directory, backup: backup)
        let removeRecord: Bool
        switch record.state {
        case .absent:
            removeRecord = false
        case .key:
            removeRecord = true
        case .unusable(let phrase) where phrase == InstallKeyPhrase.recordForeign:
            // Another directory's record: its owner still needs it.
            removeRecord = false
        case .unusable(let phrase):
            // Whose record it is cannot be confirmed, so neither it nor the
            // key is removed.
            throw MigrationError.installKeyUnavailable(path: record.url.path, detail: phrase)
        }
        // The staging temps of this directory's record are listed with the
        // other checks, so a backup folder that cannot be listed refuses before
        // anything is deleted. They are unlinked last, below.
        let temps = try listBackupTempNames(
            in: backup.folder,
            recordName: installKeyBackupRecordName(forDirectory: directory),
            recordPath: record.url.path)

        // Deletions: the key file first, then the record. An entry that
        // vanished since the checks is already removed, which is the outcome
        // asked for.
        if kind == .regular, let code = unlinkErrno(url) {
            throw MigrationError.installKeyUnavailable(
                path: url.path, detail: "remove the key file: \(osErrorText(code: code))")
        }
        if removeRecord, let code = unlinkErrno(record.url) {
            throw MigrationError.installKeyUnavailable(
                path: record.url.path, detail: "remove the key backup: \(osErrorText(code: code))")
        }
        // Last: the staging temps listed above. A temp is left only when a
        // record write stops before its temp is unlinked (see
        // `writeBackupRecordFile`), so the unlinks run whether or not a record
        // was unlinked above.
        try unlinkBackupTemps(temps, in: backup.folder, recordPath: record.url.path)
    }

    /// Unlinks the staging temps that `listBackupTempNames` returned for the
    /// record in `folder` (R-33), each by its own name. Unlink never follows a
    /// link. A name that vanished since the listing is already gone, which
    /// `unlinkErrno` reports as success. A failure is `installKeyUnavailable` at
    /// `recordPath`, the record location.
    private static func unlinkBackupTemps(
        _ names: [String], in folder: URL, recordPath: String
    ) throws {
        for name in names {
            if let code = unlinkErrno(folder.appendingPathComponent(name)) {
                throw MigrationError.installKeyUnavailable(
                    path: recordPath, detail: "remove the key backup: \(osErrorText(code: code))")
            }
        }
    }
}
#endif
