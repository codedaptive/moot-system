//! The bytes available on a file's volume, for maintenance statistics.

use super::*;

/// Available bytes on the volume holding `path` (statvfs on the parent
/// directory). None when the capacity cannot be determined — the caller
/// treats that as "skip the preflight".
#[cfg(unix)]
pub(super) fn maintenance_volume_available_bytes(path: &str) -> Option<i64> {
    use std::os::unix::ffi::OsStrExt;
    if path.is_empty() || path.starts_with(":memory:") {
        return None;
    }
    let parent = std::path::Path::new(path).parent()?;
    let dir = if parent.as_os_str().is_empty() {
        std::ffi::CString::new(".").ok()?
    } else {
        std::ffi::CString::new(parent.as_os_str().as_bytes()).ok()?
    };
    let mut stat: libc::statvfs = unsafe { std::mem::zeroed() };
    let rc = unsafe { libc::statvfs(dir.as_ptr(), &mut stat) };
    if rc != 0 {
        return None;
    }
    Some((stat.f_bavail as i64).saturating_mul(stat.f_frsize as i64))
}

#[cfg(not(unix))]
pub(super) fn maintenance_volume_available_bytes(_path: &str) -> Option<i64> {
    None
}
