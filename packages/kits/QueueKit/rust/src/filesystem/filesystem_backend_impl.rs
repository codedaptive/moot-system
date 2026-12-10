// impl FilesystemBackend: kept whole, one inherent impl block over the backend's private state (S-535).

use std::fs;
use std::path::PathBuf;
use std::time::{Duration, SystemTime};

use substrate_types::hlc::HLCGenerator;

use crate::backend::{QueueBackend, WatchHandler};
use crate::error::QueueError;
use crate::job::HLC;

use super::{rename_no_replace, FilesystemBackend, CLAIM_PREFIX_LEN, STALE_TMP, WATCH_POLL_INTERVAL};

impl FilesystemBackend {
    pub fn new(root: impl Into<PathBuf>, node_id: i32) -> Result<Self, QueueError> {
        Self::with_hlc_generator(root, HLCGenerator::new(node_id))
    }

    pub(super) fn tmp_dir(&self) -> PathBuf { self.root.join("tmp") }
    pub(super) fn new_dir(&self) -> PathBuf { self.root.join("new") }
    pub(super) fn cur_dir(&self) -> PathBuf { self.root.join("cur") }
    pub(super) fn claim_dir(&self) -> PathBuf { self.root.join("claim") }
    pub(super) fn done_dir(&self) -> PathBuf { self.root.join("done") }

    /// Atomically claim `new/<entry>`, returning true if THIS caller won.
    ///
    /// A direct replacing `rename(new/X → cur/X)` is NOT a safe claim: POSIX mandates
    /// that when `old` and `new` resolve to the same existing file, rename
    /// returns success and performs no action. In the concurrent-drain race a
    /// losing drainer can resolve `src` before the winner's rename commits and
    /// `dst` after it — both then reference the same inode and the loser gets
    /// a success no-op, i.e. a duplicate claim.
    ///
    /// So the claim is two native no-replace renames:
    ///   1. `new/<entry>` → `claim/<32hex>-<entry>` — the destination is
    ///      unique to this claim attempt and does not pre-exist, so the
    ///      same-file rule can never manufacture a second success; exactly one
    ///      caller wins, every loser gets ENOENT.
    ///   2. `claim/<32hex>-<entry>` → `cur/<entry>` — the winner exclusively
    ///      owns the claim file. An occupied `cur/<entry>` fails without replacing
    ///      it, leaving the claimed job safe in `claim/` for reclamation. Successful
    ///      claims keep `cur/` names unchanged for `complete`/`in_flight`/`reclaim_in_flight`.
    ///
    /// A crash between the two renames strands the file in `claim/`; the
    /// mount-time `reclaim_in_flight` sweeps it back to `new/`.
    pub(super) fn claim_entry(&self, entry: &str) -> Result<bool, QueueError> {
        let src = self.new_dir().join(entry);
        let claim_name = format!("{}-{}", uuid::Uuid::new_v4().simple(), entry);
        let claim_path = self.claim_dir().join(&claim_name);
        match rename_no_replace(&src, &claim_path) {
            Ok(()) => {}
            // A concurrent drainer moved it out of new/ first — it won.
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(false),
            Err(e) => return Err(QueueError::RenameFailed {
                from: src.display().to_string(),
                to: claim_path.display().to_string(),
                msg: e.to_string(),
            }),
        }
        let dst = self.cur_dir().join(entry);
        // Fail-closed (SPEC §5 B-3): if the publish rename fails, the job is
        // safe in claim/ and the next mount's reclaim recovers it.
        rename_no_replace(&claim_path, &dst).map_err(|e| QueueError::RenameFailed {
            from: claim_path.display().to_string(),
            to: dst.display().to_string(),
            msg: e.to_string(),
        })?;
        Ok(true)
    }

    /// Crash recovery: move every job left in `cur/` (claimed by a prior process
    /// that exited before completing it) back to `new/`, and sweep any file
    /// stranded in `claim/` (a crash between the two claim renames — see
    /// `claim_entry`) back to `new/` under its original name, so the next
    /// `drain_available` re-drives all of them.
    ///
    /// Safe to call ONLY at mount, when no drain session is live: a freshly
    /// started process owns no in-flight work, so every entry in `cur/` and
    /// `claim/` is a crash orphan from a prior run. With one writer per estate
    /// this holds. Returns the number of jobs reclaimed (both slots).
    pub fn reclaim_in_flight(&self) -> Result<usize, QueueError> {
        let mut reclaimed = 0usize;

        // claim/ sweep first: strip the fixed `<32hex>-` prefix to recover the
        // original filename. A name too short to carry the prefix is not ours
        // (only claim_entry writes here) and is left in place.
        let mut claim_entries: Vec<String> = fs::read_dir(self.claim_dir())
            .map_err(|e| QueueError::BackendUnavailable(format!("list claim/: {}", e)))?
            .filter_map(Result::ok)
            .filter_map(|e| e.file_name().into_string().ok())
            .collect();
        claim_entries.sort();
        for entry in claim_entries {
            if entry.len() <= CLAIM_PREFIX_LEN
                || entry.as_bytes()[CLAIM_PREFIX_LEN - 1] != b'-' {
                continue;
            }
            let src = self.claim_dir().join(&entry);
            let dst = self.new_dir().join(&entry[CLAIM_PREFIX_LEN..]);
            match rename_no_replace(&src, &dst) {
                Ok(()) => reclaimed += 1,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
                Err(e) => {
                    return Err(QueueError::RenameFailed {
                        from: src.display().to_string(),
                        to: dst.display().to_string(),
                        msg: e.to_string(),
                    })
                }
            }
        }

        let mut entries: Vec<String> = fs::read_dir(self.cur_dir())
            .map_err(|e| QueueError::BackendUnavailable(format!("list cur/: {}", e)))?
            .filter_map(Result::ok)
            .filter_map(|e| e.file_name().into_string().ok())
            .collect();
        entries.sort();
        for entry in entries {
            let src = self.cur_dir().join(&entry);
            let dst = self.new_dir().join(&entry);
            match rename_no_replace(&src, &dst) {
                Ok(()) => reclaimed += 1,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
                Err(e) => {
                    return Err(QueueError::RenameFailed {
                        from: src.display().to_string(),
                        to: dst.display().to_string(),
                        msg: e.to_string(),
                    })
                }
            }
        }
        Ok(reclaimed)
    }

    pub(super) fn ensure_maildir(&self) -> Result<(), QueueError> {
        for sub in &["tmp", "new", "cur", "claim", "done"] {
            let p = self.root.join(sub);
            fs::create_dir_all(&p).map_err(|e|
                QueueError::DirectoryCreationFailed(format!("{}: {}", p.display(), e)))?;
        }
        Ok(())
    }

    pub(super) fn clean_stale_tmp(&self) -> Result<(), QueueError> {
        let tmp = self.tmp_dir();
        if !tmp.exists() { return Ok(()); }
        // SPEC I-8: sanctioned infrastructure clock read (tmp/ stale sweep).
        let now = SystemTime::now();
        for entry in fs::read_dir(&tmp).map_err(QueueError::from)? {
            let entry = entry.map_err(QueueError::from)?;
            if let Ok(meta) = entry.metadata() {
                if let Ok(mtime) = meta.modified() {
                    if now.duration_since(mtime).unwrap_or(Duration::ZERO) > STALE_TMP {
                        let _ = fs::remove_file(entry.path());
                    }
                }
            }
        }
        Ok(())
    }

    /// Run bounded claim passes until `new/` yields nothing, handing every
    /// claimed job to `handler`. A stopped process holds at most one pass of
    /// claimed jobs.
    pub(super) fn drain_new_until_empty(&self, handler: &WatchHandler) -> Result<(), QueueError> {
        loop {
            let pairs = self.drain_available(crate::backend::DEFAULT_CLAIM_BATCH_LIMIT)?;
            if pairs.is_empty() {
                return Ok(());
            }
            for (job, session_id) in pairs {
                handler(job, session_id)?;
            }
        }
    }

    /// 200 ms poll loop — the watch fallback shared by both build configurations.
    ///
    /// Active in two scenarios:
    ///   1. `watch` feature disabled (no-watch build) — sole watcher implementation.
    ///   2. `watch` feature enabled but `RecommendedWatcher` setup failed at
    ///      runtime (inotify watch-limit exhausted, unsupported filesystem, etc.)
    ///      — automatic fallback from the evented path.
    ///
    /// Drain-first: jobs present before this is called are drained in the initial
    /// pass, not lost. Each 200 ms tick is treated as a wake hint; drain_available()
    /// is the authority on what is claimable. Spurious ticks that find new/ empty
    /// drain to nothing and loop. A drain error propagates fail-closed (SPEC §5 B-3).
    ///
    /// Exposed as `pub` so integration tests can call it directly to verify the
    /// fallback path's contract without triggering evented watcher setup.
    /// Not part of the `QueueBackend` trait — this is an inherent helper on
    /// `FilesystemBackend` specifically.
    pub fn poll_watch_loop(&self, handler: WatchHandler) -> Result<(), QueueError> {
        // Drain anything already present before entering the poll loop so jobs
        // that arrived before watch() was called are not lost.
        self.drain_new_until_empty(&handler)?;

        loop {
            std::thread::sleep(WATCH_POLL_INTERVAL);
            // Each tick is treated as a wake hint; drain_available() is the
            // authority. Spurious ticks that find new/ empty drain to nothing.
            self.drain_new_until_empty(&handler)?;
        }
    }

    pub(super) fn next_hlc(&self) -> Result<HLC, QueueError> {
        // SPEC I-8: sanctioned infrastructure clock read (HLC physical time at completion).
        let now_ms: i64 = SystemTime::now()
            .duration_since(SystemTime::UNIX_EPOCH)
            .map(|d| d.as_millis() as i64).unwrap_or(0);
        self.hlc.next(now_ms)
    }
}
