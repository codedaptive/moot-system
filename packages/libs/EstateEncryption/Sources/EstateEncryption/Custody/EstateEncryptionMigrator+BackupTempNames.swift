import Foundation

#if MOOTX01_HARNESS_KEYFILE
extension EstateEncryptionMigrator {
    /// The names in `folder` that are staging temps of `recordName`. This is a
    /// check and unlinks nothing: `removeInstallKey` lists before its first
    /// deletion, so an unlistable folder refuses with the key and the record
    /// still in place. Each name is lstat'ed before it is returned: a regular
    /// file is listed, a name that vanished is skipped, and any other entry
    /// throws `installKeyUnavailable` naming that temp, with nothing deleted.
    /// The listing finishes before any name is returned. An absent folder has
    /// no names.
    /// Internal, not private: its one caller is in EstateEncryptionMigrator+RemoveInstallKey.swift.
    static func listBackupTempNames(
        in folder: URL, recordName: String, recordPath: String
    ) throws -> [String] {
        guard let stream = opendir(folder.path) else {
            let code = errno
            if code == ENOENT { return [] }
            throw MigrationError.installKeyUnavailable(
                path: recordPath, detail: "remove the key backup: \(osErrorText(code: code))")
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                let code = errno
                if code != 0 {
                    throw MigrationError.installKeyUnavailable(
                        path: recordPath,
                        detail: "remove the key backup: \(osErrorText(code: code))")
                }
                break
            }
            let name: [UInt8] = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                // `d_name` is NUL-terminated on every platform (`d_namlen`
                // is Darwin only).
                Array(raw.prefix(while: { $0 != 0 }))
            }
            if isBackupTempName(name, recordName: recordName) {
                let tempName = String(decoding: name, as: UTF8.self)
                let tempURL = folder.appendingPathComponent(tempName)
                // lstat, never stat: a link at the name is refused, not followed.
                switch lstatKind(tempURL) {
                case .success(.absent):
                    // Vanished since readdir: already gone, nothing to remove.
                    continue
                case .success(.regular):
                    names.append(tempName)
                case .success(.occupied):
                    throw MigrationError.installKeyUnavailable(
                        path: tempURL.path, detail: InstallKeyPhrase.stagingTempNotRegular)
                case .failure(let error):
                    throw MigrationError.installKeyUnavailable(
                        path: tempURL.path,
                        detail: InstallKeyPhrase.stagingTempUninspectable(osErrorText(error)))
                }
            }
        }
        return names
    }

    /// True when `name` is exactly `.<recordName>.<16 lowercase hex>.tmp`, the
    /// name `writeBackupRecordFile` gives a staging temp. Compared as bytes. The
    /// length is checked before any byte is indexed, so a short name is false
    /// rather than a trap.
    private static func isBackupTempName(_ name: [UInt8], recordName: String) -> Bool {
        let prefix = Array(".\(recordName).".utf8)
        let suffix = Array(".tmp".utf8)
        let hexStart = prefix.count
        guard name.count == hexStart + 16 + suffix.count,
            name.starts(with: prefix),
            name.suffix(suffix.count).elementsEqual(suffix)
        else { return false }
        return name[hexStart..<(hexStart + 16)].allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x61...0x66).contains(byte)
        }
    }
}
#endif
