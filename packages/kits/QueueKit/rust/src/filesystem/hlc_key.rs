// hlc_key: a job's submit HLC as a sort key.

use crate::job::Job;

/// The submit HLC as a sort key, oldest first.
pub(super) fn hlc_key(job: &Job) -> (i64, i32, i32) {
    let hlc = &job.submitted_at;
    (hlc.physical_time, hlc.logical_count, hlc.node_id)
}
