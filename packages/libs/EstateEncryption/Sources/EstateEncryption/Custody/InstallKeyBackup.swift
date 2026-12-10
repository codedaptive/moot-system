import Foundation

#if MOOTX01_HARNESS_KEYFILE
extension EstateEncryptionMigrator {
    /// Where the backup of an install key is kept. One record per key
    /// directory; see `installKeyBackupRecordName(forDirectory:)`.
    ///
    /// Swift carries only the directory form; there is no Windows Swift build.
    public enum InstallKeyBackup: Equatable, Sendable {
        /// A folder only the user can reach (0700), one 0600 record file per
        /// key directory. Created on first write if absent.
        case directory(URL)

        /// The backup folder. Swift has only the directory form, so this is
        /// total; it keeps the custody code free of unreachable branches.
        var folder: URL {
            switch self {
            case .directory(let url): return url
            }
        }

        /// `$HOME/.mootx01-key-backup`. Throws `installKeyUnavailable` when
        /// `HOME` is unset or empty (R-12 K-9), and when it is set but is not
        /// an absolute path: guessing a home would put a key backup somewhere
        /// the user will never look for it, and a relative `HOME` would put it
        /// under whichever directory the tool was started in.
        public static func platformDefault() throws -> InstallKeyBackup {
            try platformDefault(home: ProcessInfo.processInfo.environment["HOME"])
        }

        /// `platformDefault()` with the home directory passed in, so the unset
        /// and relative branches are testable without mutating the process
        /// environment under a parallel test runner. Absolute means a leading
        /// "/"; nothing is resolved against the working directory.
        static func platformDefault(home: String?) throws -> InstallKeyBackup {
            guard let home, !home.isEmpty else {
                throw MigrationError.installKeyUnavailable(
                    path: "$HOME/\(installKeyBackupFolderName)",
                    // The K-7 wording; the tests assert it verbatim.
                    detail: "HOME is not set, so there is no place to keep the install key "
                        + "backup; set HOME to your home directory and start again")
            }
            // A relative HOME is refused rather than resolved: the backup folder
            // would then depend on where the tool was started. The detail text is
            // the same in both ports; the HOME value in it has its display-escape
            // scalars escaped (`escapeControlScalars`, the `isEscapedInDisplay` set)
            // and is otherwise as given.
            guard home.hasPrefix("/") else {
                let shown = escapeControlScalars(home)
                throw MigrationError.installKeyUnavailable(
                    path: "$HOME/\(installKeyBackupFolderName)",
                    detail: "HOME is \"\(shown)\", which is not an absolute path, so the install key "
                        + "backup folder would depend on the current directory; set HOME to your "
                        + "home directory and start again")
            }
            return .directory(
                URL(fileURLWithPath: home, isDirectory: true)
                    .appendingPathComponent(installKeyBackupFolderName, isDirectory: true))
        }

        /// `value` with each scalar that `isEscapedInDisplay` names written as
        /// `\u{hex}`, in lowercase hex with no leading zeros. That set is the
        /// display escape set: U+0000-U+001F, U+007F-U+009F, U+061C, U+200E,
        /// U+200F, U+2028-U+2029, U+202A-U+202E and U+2066-U+2069. The set is
        /// shared, not copied, so the HOME detail and the display text cannot
        /// drift apart. Every other scalar is written as it is. Rust's
        /// `escape_control_scalars` writes the same text, so the detail matches in
        /// both ports.
        private static func escapeControlScalars(_ value: String) -> String {
            var out = ""
            for scalar in value.unicodeScalars {
                if isEscapedInDisplay(scalar.value) {
                    out += "\\u{" + String(scalar.value, radix: 16) + "}"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
            return out
        }
    }
}
#endif
