// newest_submitted_at: the greatest submit HLC among one stream's jobs in new/, claim/ and cur/.

use std::fs;
use std::path::Path;

use crate::error::QueueError;
use crate::job::{StreamId, HLC};

use super::FilesystemBackend;

/// The greatest `submitted_at` among `stream`'s pending (`new/`, and `claim/`
/// between the two claim renames) and in-flight (`cur/`) jobs, or `None`.
///
/// The directories are read in the order a job moves through them, so a job
/// moving forward during the read is seen at least once. A backward move is
/// not covered: a concurrent `reclaim_in_flight` that moves a job from `cur/`
/// (or `claim/`) to `new/` after `new/` was read hides that job from the read.
/// A caller that needs an exact newest stamp holds its own lock around
/// reclaim. `done/` is never read and no file moves. A missing directory is
/// empty; any other listing error, or an entry the listing cannot return, is
/// `BackendUnavailable`.
/// A file gone before it is read (a job that moved forward is shown by a later
/// directory; a job completed out of `cur/` has left the pending set) and a
/// file that does not decode are skipped; any other read error is
/// `BackendUnavailable`, so an unreadable job never reads as absent.
pub(super) fn newest_submitted_at(
    backend: &FilesystemBackend,
    stream: &StreamId,
) -> Result<Option<HLC>, QueueError> {
    let mut stamps = Vec::new();
    for dir in [backend.new_dir(), backend.claim_dir(), backend.cur_dir()] {
        stamps.extend(stream_stamps(&dir, stream)?);
    }
    Ok(stamps.into_iter().max_by_key(|h| (h.physical_time, h.logical_count, h.node_id)))
}

fn stream_stamps(dir: &Path, stream: &StreamId) -> Result<Vec<HLC>, QueueError> {
    let unavailable = |e: std::io::Error| {
        QueueError::BackendUnavailable(format!("newest_submitted_at list {}: {e}", dir.display()))
    };
    let entries = match fs::read_dir(dir) {
        Ok(rd) => rd,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(e) => return Err(unavailable(e)),
    };
    let mut stamps = Vec::new();
    for entry in entries {
        let entry = entry.map_err(unavailable)?;
        let path = entry.path();
        let bytes = match fs::read(&path) {
            Ok(bytes) => bytes,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
            Err(e) => return Err(QueueError::BackendUnavailable(
                format!("newest_submitted_at read {}: {e}", path.display()))),
        };
        let Ok(job) = crate::job::decode_job(&bytes) else { continue };
        if &job.stream_id == stream {
            stamps.push(job.submitted_at);
        }
    }
    Ok(stamps)
}
