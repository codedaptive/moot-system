//! db.key is created atomically, owner-only, and never through a planted symlink.

use crate::common;
use common::ScratchDir;

// ─────────────────────────────────────────────────────────────────
// db.key atomic creation
//
// The key file must be created with O_CREAT|O_EXCL (create_new) so:
//   (a) permissions are set atomically at inode creation time — no window
//       where the file is world/group-readable.
//   (b) a pre-planted symlink at the key path is refused (O_EXCL does not
//       follow symlinks for the final path component on POSIX platforms).
// ─────────────────────────────────────────────────────────────────

#[test]
#[cfg(unix)]
fn key_file_permissions_are_0600_at_creation() {
    use persistence_kit::ensure_install_key;
    use std::os::unix::fs::PermissionsExt;

    // A scratch directory of its own, removed when the test ends, pass or fail.
    let scratch = ScratchDir::new("pk_keytest");
    let dir = scratch.path().to_path_buf();

    ensure_install_key(&dir).expect("ensure_install_key must succeed");

    let key_path = dir.join("db.key");
    let meta = std::fs::metadata(&key_path).expect("key file must exist");
    let mode = meta.permissions().mode() & 0o777;
    assert_eq!(
        mode, 0o600,
        "db.key must be 0o600 from creation — got {:#o}",
        mode
    );
}

#[test]
#[cfg(unix)]
fn key_file_creation_refuses_pre_planted_symlink() {
    use persistence_kit::ensure_install_key;

    // A scratch directory of its own, removed when the test ends, pass or fail.
    let scratch = ScratchDir::new("pk_symlinktest");
    let dir = scratch.path().to_path_buf();
    let key_path = dir.join("db.key");

    // Plant a dangling symlink at the key path before the key is created.
    // O_CREAT|O_EXCL must refuse to follow it and must return an error.
    let nowhere = dir.join("_nonexistent_target");
    std::os::unix::fs::symlink(&nowhere, &key_path)
        .expect("failed to create test symlink");

    let result = ensure_install_key(&dir);
    // The symlink must still be there — we must not have overwritten it.
    let symlink_intact = key_path
        .symlink_metadata()
        .map(|m| m.file_type().is_symlink())
        .unwrap_or(false);
    assert!(
        result.is_err(),
        "ensure_install_key must fail when a symlink already exists at the key path"
    );
    assert!(
        symlink_intact,
        "the pre-planted symlink must still exist after the rejected create"
    );
}
