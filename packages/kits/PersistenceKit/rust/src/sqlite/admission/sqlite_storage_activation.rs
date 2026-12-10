//! The members of `SqliteStorage` that follow an admission: the
//! `with_open_step_hook` test seam, `admitted_file_state` and `activate`, as
//! one impl block. `admit` itself is in `sqlite_storage_admission.rs`.

#[cfg(any(test, feature = "test-support"))]
use std::path::Path;

use rusqlite::config::DbConfig;
use rusqlite::DatabaseName;

use super::file_backend_of::backend_path;
use super::lift_admission_hold::lift_admission_hold;
#[cfg(any(test, feature = "test-support"))]
use super::sqlite_open_step::{SqliteOpenStep, OPEN_STEP_HOOK};
use super::{OpenPhase, SqliteEstateFileState};
use crate::sqlite::{map_sql_err, SqliteStorage};
use crate::{StorageError, StorageResult};

impl SqliteStorage {
    /// Test seam (`cfg(test)` or the `test-support` feature only): run `body`
    /// with `hook` called at every `SqliteOpenStep` that `admit` reaches on this thread,
    /// with the step and the call's path. The hook is cleared when `body`
    /// returns or panics. Calls on other threads never reach it. Not nested:
    /// an inner call replaces the outer hook and clears it on return.
    #[cfg(any(test, feature = "test-support"))]
    pub fn with_open_step_hook<R>(hook: impl FnMut(SqliteOpenStep, &Path) + 'static, body: impl FnOnce() -> R) -> R {
        struct Remove;
        impl Drop for Remove {
            fn drop(&mut self) {
                OPEN_STEP_HOOK.with(|slot| slot.borrow_mut().take());
            }
        }
        OPEN_STEP_HOOK.with(|slot| *slot.borrow_mut() = Some(Box::new(hook)));
        let _remove = Remove;
        body()
    }

    /// The file state the admission open found: `Some` for a storage from
    /// `admit` (before and after `activate`), `None` for a storage from `new`.
    pub fn admitted_file_state(&self) -> Option<SqliteEstateFileState> {
        // A poisoned lock still holds a whole phase: it is Copy and written
        // only after a successful lift (`activate`), so the guard is recovered.
        match self.inner.lock().unwrap_or_else(|p| p.into_inner()).phase {
            OpenPhase::Admitted(state) | OpenPhase::Activated(state) => Some(state),
            OpenPhase::Ordinary => None,
        }
    }

    /// Complete an admitted open: writes are allowed again
    /// (`PRAGMA query_only = 0`), the close checkpoints again
    /// (`SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE = 0`), and the setup the ordinary
    /// constructor runs at open follows: `journal_mode=WAL`,
    /// `synchronous=NORMAL`, `journal_size_limit`, `foreign_keys=ON`,
    /// `mmap_size`, then the configured `cache_size` and `temp_store` PRAGMAs
    /// (`EstateConfiguration::sqlite_cache_size`, `sqlite_temp_store`). No chmod: this
    /// port chmods only a file its constructor created. Afterwards the storage
    /// behaves as one from `SqliteStorage::new`.
    ///
    /// A connection SQLite opened read-only (the file is not writable at the
    /// OS level, e.g. mode 0444) is `BackendError`, and the storage stays
    /// admitted. A no-op on an ordinary or already activated storage.
    pub fn activate(&self) -> StorageResult<()> {
        let _turn = self.tx_coord.write_turn();
        let mut inner = self.inner.lock().map_err(|_| StorageError::BackendError {
            underlying: "activate: the connection lock is poisoned".into(),
        })?;
        let state = match inner.phase {
            OpenPhase::Admitted(state) => state,
            OpenPhase::Ordinary | OpenPhase::Activated(_) => return Ok(()),
        };
        let read_only = inner
            .conn
            .is_readonly(DatabaseName::Main)
            .map_err(|e| map_sql_err(e, "<activate>"))?;
        if read_only {
            return Err(StorageError::BackendError {
                underlying: format!(
                    "activate: the estate file {:?} opened read-only (it is not writable at the OS level); \
                     the admitted storage stays read-only",
                    backend_path(&self.config)
                ),
            });
        }
        match lift_admission_hold(&inner.conn, &self.config) {
            Ok(()) => {
                inner.phase = OpenPhase::Activated(state);
                Ok(())
            }
            Err(error) => {
                // Put the hold back, so the storage stays as admitted as its
                // phase says it is.
                let _ = inner.conn.execute_batch("PRAGMA query_only = 1");
                let _ = inner.conn.set_db_config(DbConfig::SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, true);
                Err(error)
            }
        }
    }
}
