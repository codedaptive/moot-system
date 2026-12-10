//! The `.pre-encryption` aside path the orphan guard probes.

use std::path::{Path, PathBuf};

/// The aside the guard probes: `path` with `.pre-encryption` appended to its file
/// name, built from the components of `path`. `None` when `path` names no file.
///
/// This is not `sibling`. `sibling` keeps `.` components in the text it returns, and
/// for a path ending in `..` it returns `<path>/.pre-encryption` instead of saying
/// there is no file. Its other callers depend on that text, so it is left as it is.
///
/// `.` components are dropped: they name nothing, and the aside should be spelled
/// plainly in the message. `..` is kept as written, on purpose. The kernel resolves
/// `..` at the probe, after it has followed any symbolic link earlier in the path. With
/// `link` pointing at `<dir>/real/sub`, `<dir>/link/../estate.sqlite` names
/// `<dir>/real/estate.sqlite`. Reducing the `..` in the text would name
/// `<dir>/estate.sqlite`, a different file, and the probe would look in the wrong
/// place.
///
/// A relative path is joined to the current directory first, so the aside is absolute
/// and names the same file wherever the message is read. If the current directory
/// cannot be read, the relative path is used as given. Components stay `OsStr` from
/// start to finish and are never converted through `str`, so a name whose bytes are
/// not UTF-8 keeps them exactly. The Swift port has no vector for that case, because
/// APFS cannot name such a file.
pub(crate) fn pre_encryption_aside(path: &Path) -> Option<PathBuf> {
    use std::path::Component;
    if path.as_os_str().is_empty() {
        return None;
    }
    let absolute = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .map(|cwd| cwd.join(path))
            .unwrap_or_else(|_| path.to_path_buf())
    };
    let mut kept: Vec<Component<'_>> = Vec::new();
    for component in absolute.components() {
        if !matches!(component, Component::CurDir) {
            kept.push(component);
        }
    }
    // The last component must be a file name. A root, a prefix, or a trailing `..`
    // names no file, so there is no aside.
    let Some(Component::Normal(last)) = kept.pop() else {
        return None;
    };
    let mut name = last.to_os_string();
    name.push(".pre-encryption");
    let mut aside = PathBuf::new();
    for component in kept {
        aside.push(component.as_os_str());
    }
    aside.push(name);
    Some(aside)
}
