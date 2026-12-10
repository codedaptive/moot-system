//! The non-Windows install key backup location for a given `HOME` value.

use crate::{is_escaped_scalar, InstallKeyBackup, MigrationError, MigrationResult, INSTALL_KEY_BACKUP_DIRECTORY_NAME};
use std::path::PathBuf;

/// The non-Windows backup location for a given `HOME` value, the body of
/// `InstallKeyBackup::platform_default`. Tests call it with the value directly:
/// a test that set the process environment would race the other tests in the
/// binary.
///
/// `None` and an empty value are refused as a missing `HOME`. A value that is
/// not an absolute path is refused as a relative one, and its detail carries
/// the value with each control, bidi and line-separator scalar written as
/// `\u{hex}` (see `escape_control_scalars`). Both refusals are `InstallKeyUnavailable` at the
/// `$HOME` path.
#[cfg(not(windows))]
pub(crate) fn platform_default_from_home(
    home: Option<std::ffi::OsString>,
) -> MigrationResult<InstallKeyBackup> {
    let home = match home {
        Some(home) if !home.is_empty() => PathBuf::from(home),
        _ => {
            return Err(MigrationError::InstallKeyUnavailable {
                path: format!("$HOME/{INSTALL_KEY_BACKUP_DIRECTORY_NAME}"),
                detail: "HOME is not set, so there is no place to keep the install key \
                         backup; set HOME to your home directory and start again"
                    .to_string(),
            })
        }
    };
    if !home.is_absolute() {
        return Err(MigrationError::InstallKeyUnavailable {
            path: format!("$HOME/{INSTALL_KEY_BACKUP_DIRECTORY_NAME}"),
            detail: format!(
                "HOME is \"{}\", which is not an absolute path, so the install key backup \
                 folder would depend on the current directory; set HOME to your home \
                 directory and start again",
                escape_control_scalars(&home.to_string_lossy())
            ),
        });
    }
    Ok(InstallKeyBackup::Directory(home.join(INSTALL_KEY_BACKUP_DIRECTORY_NAME)))
}

/// `value` with each scalar of the display escape set (`is_escaped_scalar`)
/// written as `\u{<lowercase hex>}`, for an error detail. The set is U+0000 to
/// U+001F, U+007F to U+009F, U+061C, U+200E, U+200F, U+2028 and U+2029, U+202A to
/// U+202E and U+2066 to U+2069: the C0 and C1 controls a terminal acts on rather
/// than shows, the bidi marks, embeddings, overrides and isolates that reorder
/// the text around them, and the line and paragraph separators that break the
/// line like `\n`. So a `HOME` value cannot move the cursor, overwrite or reorder
/// the line it is printed on, or end it early. One set serves the display escape
/// and this one, so the two lists cannot drift. Every other scalar is kept as it
/// is, and `escape_unicode` writes lowercase hex with no leading zeros (unlike
/// `escaped_for_display`, which writes four uppercase digits). A value that is not
/// UTF-8 arrives here already converted lossily.
#[cfg(not(windows))]
fn escape_control_scalars(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for ch in value.chars() {
        if is_escaped_scalar(ch) {
            out.extend(ch.escape_unicode());
        } else {
            out.push(ch);
        }
    }
    out
}
