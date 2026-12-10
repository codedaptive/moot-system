
use std::fs;
use std::path::Path;

use crate::error::QueueError;
use crate::identifier::validate_identifier;
use crate::job::{Job, StreamId};

/// The `done/` job files of `stream` submitted before `submitted_before_ms`,
/// with their file names, in name order. A file that does not read or decode,
/// whose stored id is not a valid identifier (the id names the signal path),
/// or whose signal is absent is not a done job and is left out.
pub(super) fn purgeable_done_jobs(
    done: &Path,
    stream: &StreamId,
    submitted_before_ms: i64,
) -> Result<Vec<(Job, String)>, QueueError> {
    let rd = match fs::read_dir(done) {
        Ok(rd) => rd,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(e) => return Err(QueueError::BackendUnavailable(format!("list done/: {e}"))),
    };
    let mut names: Vec<String> = rd
        .filter_map(Result::ok)
        .filter_map(|e| e.file_name().into_string().ok())
        .filter(|n| !n.ends_with(".signal"))
        .collect();
    names.sort();
    Ok(names
        .into_iter()
        .filter_map(|name| {
            let job = crate::job::decode_job(&fs::read(done.join(&name)).ok()?).ok()?;
            let purgeable = job.stream_id == *stream
                && validate_identifier(&job.id.0).is_ok()
                && job.submitted_at.physical_time < submitted_before_ms
                && done.join(format!("{}.signal", job.id.0)).is_file();
            purgeable.then_some((job, name))
        })
        .collect())
}
