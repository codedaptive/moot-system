//! Over 150 lines: `SqliteStorage::new`, one function that reads in one pass.

use super::*;

impl SqliteStorage {
    /// Open (creating if absent) the SQLite database named by the
    /// configuration's `Sqlite` backend variant. An absent or zero-byte file whose
    /// `<path>.pre-encryption` aside holds an estate is refused with the R-93
    /// guard text before the file is keyed or written (R-123 for the zero-byte
    /// case). An absent file is not opened first; a zero-byte file may already be
    /// open on the connection that classified it, with no SQL run. After keying, an inactive or unreadable cipher status on
    /// `main` returns `BackendError` carrying the cipher-check text before any
    /// other connection access or write.
    pub fn new(mut config: EstateConfiguration) -> StorageResult<Self> {
        let (path, busy) = sqlite_backend_of(&config)?;
        // Create the parent directory before opening. SQLite (via rusqlite's
        // SQLITE_OPEN_CREATE) creates the database FILE if absent but never its
        // parent directories; a path whose folder hasn't been provisioned (e.g.
        // the moot-mgr stats store on a fresh Windows install) would fail to open.
        // Parent directories are created first so both ports accept the same paths.
        // A parent-less or empty path (e.g. ":memory:") is left untouched.
        if let Some(parent) = std::path::Path::new(&path).parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent).map_err(|e| StorageError::BackendError {
                    underlying: format!("sqlite open: create parent dir {parent:?}: {e}"),
                })?;
            }
        }
        // ─── Estate DB file symlink refusal + private-mode creation ───
        //
        // A symlink pre-planted at the DB path (e.g. pointing at /etc/passwd)
        // would cause SQLite to open and write arbitrary files. Reject before
        // opening when the path is a real filesystem location (skip for
        // ":memory:" / empty paths which are in-process only).
        //
        // For EXISTING paths: `symlink_metadata` (lstat) resolves only one
        // level — if the result is a symlink rather than a regular file, refuse.
        //
        // For NEW paths (no file at the DB path): `sqlite_open_v2` (via
        // rusqlite's SQLITE_OPEN_CREATE) creates the file. After the open
        // succeeds, `set_permissions(0o600)` locks it to owner-read/write only.
        // This is best-effort: the open+permission window is not atomic (unlike
        // the O_EXCL path for db.key), but the estate DB is typically created in
        // a user-owned directory already inaccessible to other users, so the
        // residual race is low-risk. The key invariant is: a database that
        // already exists as a symlink is refused (the symlink-attack vector).
        //
        // On Windows, symlinks require elevated privileges and are uncommon;
        // the check is skipped there (platform guard below), matching the
        // db.key pattern.
        let db_is_in_memory = path.is_empty() || path == ":memory:";
        let (db_existed_before_open, db_is_regular_file) = if !db_is_in_memory {
            match lstat_refusing_symlink(&path)? {
                Ok(meta) => (true, meta.is_file()), // something exists, normal open
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => (false, false), // new file
                Err(e) => {
                    return Err(StorageError::BackendError {
                        underlying: format!("sqlite open: stat {path:?}: {e}"),
                    });
                }
            }
        } else {
            (true, false) // in-memory: skip all file-mode logic
        };

        // The file decides how it is keyed (rulings R-32, R-38, R-55; see
        // `decide_file_key`). This is the single point where every estate
        // opener (DrawerStore, the Corpus/Vector second handles, recipes) passes
        // its file through the pre-encryption orphan guard (R-93, ESTATEENCRYPTION
        // § 4.1) and, for every configuration except row encryption, picks up the
        // install key, so no call site keys an estate itself.
        //
        // - The orphan guard applies to every non-in-memory open and runs at most
        //   once per open. A non-row-encryption open runs it inside
        //   `decide_file_key`'s `Absent`, `Empty` and `Ciphertext` arms, the states
        //   where it can refuse (the `Plaintext` arm does not call it: a plaintext
        //   file is never zero bytes). A row-encryption open does not reach
        //   `decide_file_key`, so it runs before `sqlite_open_v2` below.
        // - A plaintext-mode configuration leaves the choice to the file: a
        //   plaintext file opens plaintext (pending when an install key is
        //   there), a new file is keyed when an install key is there, and any
        //   other file is keyed with `load_install_key`'s key.
        // - A FullDatabase configuration keeps its key, except on a plaintext
        //   file, which opens plaintext with the encryption pending; the
        //   configuration this storage reports is then the plaintext one it
        //   opened with, so a shard keyed from it matches the file.
        // - RowEncryption keeps its configuration: its file is a plaintext
        //   SQLite file with encrypted content cells.
        //
        // A configured FullDatabase key that is not 32 bytes is refused first,
        // whatever the file holds, so it neither opens plaintext as pending
        // nor reaches SQLCipher (`full_database_key_hex`).
        //
        // The file is classified with no descriptor of this open's own: closing
        // one would release every POSIX lock this process holds on the file, a
        // live connection's included. An existing regular file is opened here
        // and classified through that connection's own file
        // (`estate_file_state_through`); it runs no SQL and takes no key before
        // the decision, and it is the connection this storage keeps. It opens
        // with the default flags, CREATE included, because SQLite keeps a
        // connection's open flags and applies them to an ATTACH: `merge_shard`
        // attaches a shard on this connection and relies on that ATTACH creating
        // an absent shard. No early-open failure is returned here: the open
        // below runs at its usual point and fails or creates as it would with no
        // early open. When SQLite's initialisation was refused, the file is
        // classified by `detect_estate_file_state` itself: that refusal is
        // recorded once for the whole process, so no connection here holds a lock
        // its descriptor could drop, and the open below returns the refusal after
        // any refusal `decide_file_key` makes first. Any other early-open failure classifies by a second
        // `lstat` (`estate_file_state_through`).
        config.encryption_config.full_database_key_hex()?;
        let mut encryption_pending = false;
        let classifies = !db_is_in_memory && !config.encryption_config.uses_row_crypto();
        let (early_conn, init_refusal) = match (classifies && db_is_regular_file)
            .then(|| crate::sqlite_open_v2(&path, rusqlite::OpenFlags::default()))
        {
            Some(Ok(opened)) => (opened.ok(), None),
            Some(Err(refusal)) => (None, Some(refusal)),
            None => (None, None),
        };
        if classifies {
            let configured = config.encryption_config.full_database_key().map(<[u8]>::to_vec);
            let state = crate::estate_file_state_through::estate_file_state_through(
                std::path::Path::new(&path),
                || match init_refusal {
                    Some(refusal) => Err(refusal),
                    None => Ok(early_conn.as_ref()),
                },
            );
            match crate::encryption::decide_file_key(
                std::path::Path::new(&path),
                state,
                configured.as_deref(),
                config.install_key_backup.as_ref(),
            )? {
                crate::encryption::FileKeyDecision::Keyed(key) => {
                    if configured.is_none() {
                        config.encryption_config = EstateEncryptionConfig::full_database_with_key(key);
                    }
                }
                crate::encryption::FileKeyDecision::Plaintext { pending } => {
                    encryption_pending = pending;
                    if configured.is_some() {
                        config.encryption_config = EstateEncryptionConfig::plaintext();
                    }
                }
            }
        }
        // Row encryption skips `decide_file_key`, so the orphan guard runs here
        // for it (R-93). It runs before `sqlite_open_v2`, so a refused open
        // creates no file.
        if !db_is_in_memory && config.encryption_config.uses_row_crypto() {
            crate::encryption::refuse_pre_encryption_orphan(std::path::Path::new(&path))?;
        }
        // The key literal is checked before the open below (which may create the
        // file) and before any key or SQL reaches an early connection, so a
        // refused key writes nothing, and creates a file only when one vanished
        // between the `lstat` above and the early open.
        let key_literal =
            crate::encryption::raw_key_hex_literal(config.encryption_config.full_database_key_hex()?.as_deref())?;
        let conn = match early_conn {
            Some(conn) => conn,
            None => crate::sqlite_open_v2(&path, rusqlite::OpenFlags::default())?
                .map_err(|e| StorageError::BackendError {
                    underlying: format!("sqlite open: {e}"),
                })?,
        };
        disable_double_quoted_strings(&conn)?;

        // After a successful open of a NEW database file, lock down permissions
        // to owner-read/write (0600) so that other OS users cannot read the
        // estate. WAL sidecar files (-wal, -shm) are created by SQLite after
        // the first write; they inherit the directory's umask, not the DB file's
        // mode. This call is best-effort (permissions may not be settable on all
        // filesystems) — errors are logged but do not fail the open.
        #[cfg(unix)]
        if !db_is_in_memory && !db_existed_before_open {
            use std::os::unix::fs::PermissionsExt as _;
            let perms = std::fs::Permissions::from_mode(0o600);
            if let Err(e) = std::fs::set_permissions(&path, perms) {
                eprintln!(
                    "[persistence_kit] WARNING: could not set 0600 on new database \
                     file {:?}: {}. Estate may be readable by other OS users.",
                    path, e
                );
            }
        }
        apply_whole_file_key(&conn, key_literal.as_deref())?;
        let _ = conn.busy_timeout(busy_timeout_of(busy));
        run_deferred_setup(&conn)?;
        apply_cache_and_temp_store(&conn, &config)?;
        Ok(assemble_storage(config, encryption_pending, conn, OpenPhase::Ordinary))
    }
}
