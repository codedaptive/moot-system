// dashed_job_id.rs — completion finds a job by its stored id, never by a
// file-name suffix.
//
// id may contain '-'. So "the file name ends in -<id>" does not mean "the job's
// "-a-b", and the first also ends in "-b". Each completion path reads a suffix
// candidate's bytes, decodes it, and retires it only when the stored id equals
// the requested id exactly. A candidate that does not decode, or whose stored id
// differs, is left in cur/ with no signal written.
//
// Success criteria (vectors T1 to T6 of the dashed-id contract):
//   T1. a dashed job id completes through complete_batch;
//   T2. a batch whose suffixes collide retires only the job whose stored id matches;
//   T3. a batch naming a suffix alone retires nothing when the stored id differs;
//   T4. a single complete naming a suffix alone fails with JobNotFound and moves nothing;
//   T5. a single complete for each id of a collision retires only that job;
//   T6. a batch naming the same id twice retires and counts its job once.

use std::path::{Path, PathBuf};

use queuekit::{
    filename_for_job, FilesystemBackend, Job, JobId, ObservationStatus, QueueBackend, QueueError,
    StreamId, HLC,
};
use serde_json::Map;

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!("queuekit-dashid-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&path).expect("create temp dir");
        TempDir { path }
    }

    fn cur(&self) -> PathBuf {
        self.path.join("cur")
    }

    fn done(&self) -> PathBuf {
        self.path.join("done")
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

fn make_backend(dir: &TempDir) -> FilesystemBackend {
    FilesystemBackend::new(&dir.path, 1).expect("make FilesystemBackend")
}

/// file-name prefix. The collision pairs in these tests join to the same
/// "<stream>-<id>" text, so their times must differ or the file names collide.
fn make_job(stream: &str, id: &str, physical_time: i64) -> Job {
    Job {
        id: JobId(id.to_string()),
        stream_id: StreamId(stream.to_string()),
        submitted_at: HLC {
            physical_time,
            logical_count: 0,
            node_id: 1,
        },
        priority: 50,
        payload: Vec::new(),
        extensions: Map::new(),
    }
}

/// Write every job through the public write, then claim them all into cur/.
fn write_and_claim(backend: &FilesystemBackend, jobs: &[Job]) {
    for job in jobs {
        backend.write(job).expect("write job");
    }
    let claimed = backend
        .drain_available(100_000)
        .expect("claim jobs into cur/");
    assert_eq!(claimed.len(), jobs.len(), "every written job must be claimed");
}

/// The file names directly inside `dir`, sorted.
fn names_in(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(dir)
        .expect("read directory")
        .map(|entry| {
            entry
                .expect("directory entry")
                .file_name()
                .into_string()
                .expect("UTF-8 file name")
        })
        .collect();
    names.sort();
    names
}

/// "<stream>/<id>" for every job the backend reports in flight.
fn in_flight_keys(backend: &FilesystemBackend) -> Vec<String> {
    backend
        .in_flight()
        .expect("in_flight")
        .iter()
        .map(|job| format!("{}/{}", job.stream_id.0, job.id.0))
        .collect()
}

// ---------------------------------------------------------------------------
// T1 — a dashed job id completes through complete_batch
// ---------------------------------------------------------------------------

#[test]
fn complete_batch_completes_job_with_dashed_id() {
    // The id "a-b" contains '-', so a lookup keyed on the text after the last
    // '-' can never match it. The batch must find the file by the stored id.
    let dir = TempDir::new();
    let backend = make_backend(&dir);
    let job = make_job("s", "a-b", 1);
    write_and_claim(&backend, std::slice::from_ref(&job));

    let completed = backend
        .complete_batch(&[(JobId("a-b".to_string()), ObservationStatus::Done)])
        .expect("complete_batch");

    assert_eq!(completed, 1, "a-b must complete by its stored id");
    assert!(names_in(&dir.cur()).is_empty(), "cur/ must be empty");
    assert!(
        names_in(&dir.done()).contains(&filename_for_job(&job)),
        "the job file must be in done/"
    );
    assert!(
        dir.done().join("a-b.signal").is_file(),
        "done/a-b.signal must exist"
    );
}

// ---------------------------------------------------------------------------
// T6 — a batch counts a duplicate id once
// ---------------------------------------------------------------------------

/// The second entry finds no confirmed file in cur/ and is skipped without
/// counting (SPEC B-4).
#[test]
fn complete_batch_counts_duplicate_id_once() {
    let dir = TempDir::new();
    let backend = make_backend(&dir);
    let job = make_job("x", "a-b", 1);
    write_and_claim(&backend, std::slice::from_ref(&job));

    let completed = backend
        .complete_batch(&[
            (job.id.clone(), ObservationStatus::Done),
            (job.id.clone(), ObservationStatus::Done),
        ])
        .expect("complete_batch");

    assert_eq!(completed, 1, "the duplicate id must count once");
    let mut expected = vec![filename_for_job(&job), "a-b.signal".to_string()];
    expected.sort();
    assert_eq!(
        names_in(&dir.done()),
        expected,
        "done/ must hold exactly one job file and one a-b.signal"
    );
    assert!(names_in(&dir.cur()).is_empty(), "cur/ must be empty");
}

// ---------------------------------------------------------------------------
// T2 — a batch whose suffixes collide retires only the matching job
// ---------------------------------------------------------------------------

#[test]
fn complete_batch_skips_same_suffix_of_another_stream() {
    // name "<hlc>-x-a-b". Completing "b" must retire only the x-a job, whose
    // stored id is "b". The x job, stored id "a-b", stays in cur/.
    let dir = TempDir::new();
    let backend = make_backend(&dir);
    let x_ab = make_job("x", "a-b", 1);
    let xa_b = make_job("x-a", "b", 2);
    write_and_claim(&backend, &[x_ab.clone(), xa_b.clone()]);

    let first = backend
        .complete_batch(&[(JobId("b".to_string()), ObservationStatus::Done)])
        .expect("complete_batch b");

    assert_eq!(first, 1, "b must complete the x-a job");
    assert_eq!(
        names_in(&dir.cur()),
        vec![filename_for_job(&x_ab)],
        "only the x/a-b job may remain in cur/"
    );
    assert_eq!(
        in_flight_keys(&backend),
        vec!["x/a-b".to_string()],
        "the in-flight listing must be exactly x/a-b"
    );
    assert!(
        names_in(&dir.done()).contains(&filename_for_job(&xa_b)),
        "the x-a job file must be in done/"
    );

    let second = backend
        .complete_batch(&[(JobId("a-b".to_string()), ObservationStatus::Done)])
        .expect("complete_batch a-b");

    assert_eq!(second, 1, "a-b must complete the x job");
    assert!(names_in(&dir.cur()).is_empty(), "cur/ must be empty");
    assert!(
        names_in(&dir.done()).contains(&filename_for_job(&x_ab)),
        "the x/a-b job file must be in done/"
    );
    assert!(dir.done().join("b.signal").is_file(), "done/b.signal must exist");
    assert!(dir.done().join("a-b.signal").is_file(), "done/a-b.signal must exist");
}

// ---------------------------------------------------------------------------
// T3 — a batch naming a suffix alone retires nothing when the stored id differs
// ---------------------------------------------------------------------------

#[test]
fn complete_batch_ignores_suffix_that_is_not_the_stored_id() {
    // The only file is "<hlc>-x-a-b", which ends in "-b". Its stored id is
    // "a-b", so the batch entry for "b" must not match it.
    let dir = TempDir::new();
    let backend = make_backend(&dir);
    let job = make_job("x", "a-b", 1);
    write_and_claim(&backend, std::slice::from_ref(&job));

    let completed = backend
        .complete_batch(&[(JobId("b".to_string()), ObservationStatus::Done)])
        .expect("complete_batch");

    assert_eq!(
        completed, 0,
        "a suffix match whose stored id differs must complete nothing"
    );
    assert_eq!(
        names_in(&dir.cur()),
        vec![filename_for_job(&job)],
        "the job must stay in cur/"
    );
    assert!(names_in(&dir.done()).is_empty(), "done/ must stay empty");
    assert!(
        !dir.done().join("b.signal").exists(),
        "no signal may be written for b"
    );
}

// ---------------------------------------------------------------------------
// T4 — a single complete naming a suffix alone fails with JobNotFound
// ---------------------------------------------------------------------------

#[test]
fn complete_throws_job_not_found_for_suffix_only() {
    // Same file as T3, through the single-job path. No candidate's stored id
    // is "b", so complete must return JobNotFound without renaming anything.
    let dir = TempDir::new();
    let backend = make_backend(&dir);
    let job = make_job("x", "a-b", 1);
    write_and_claim(&backend, std::slice::from_ref(&job));

    let result = backend.complete(&JobId("b".to_string()), ObservationStatus::Done, Vec::new());

    assert!(
        matches!(&result, Err(QueueError::JobNotFound(id)) if id == "b"),
        "complete(b) must fail with JobNotFound(\"b\"), got {result:?}"
    );
    assert_eq!(
        names_in(&dir.cur()),
        vec![filename_for_job(&job)],
        "the job must stay in cur/"
    );
    assert!(names_in(&dir.done()).is_empty(), "done/ must stay empty");
    assert!(
        !dir.done().join("b.signal").exists(),
        "no signal may be written for b"
    );
}

// ---------------------------------------------------------------------------
// T5 — a single complete for each id of a collision retires only that job
// ---------------------------------------------------------------------------

#[test]
fn complete_routes_colliding_suffix_by_stored_id() {
    // The T2 collision, completed one job at a time. Each complete must retire
    // only the job whose stored id is its argument, regardless of the order in
    // which cur/ lists the two files.
    let dir = TempDir::new();
    let backend = make_backend(&dir);
    let x_ab = make_job("x", "a-b", 1);
    let xa_b = make_job("x-a", "b", 2);
    write_and_claim(&backend, &[x_ab.clone(), xa_b.clone()]);

    backend
        .complete(&JobId("b".to_string()), ObservationStatus::Done, Vec::new())
        .expect("complete b");

    assert_eq!(
        names_in(&dir.cur()),
        vec![filename_for_job(&x_ab)],
        "complete(b) must retire only the x-a job"
    );
    assert!(
        names_in(&dir.done()).contains(&filename_for_job(&xa_b)),
        "the x-a job file must be in done/"
    );

    backend
        .complete(&JobId("a-b".to_string()), ObservationStatus::Done, Vec::new())
        .expect("complete a-b");

    assert!(names_in(&dir.cur()).is_empty(), "cur/ must be empty");
    assert!(
        names_in(&dir.done()).contains(&filename_for_job(&x_ab)),
        "the x/a-b job file must be in done/"
    );
    assert!(dir.done().join("b.signal").is_file(), "done/b.signal must exist");
    assert!(dir.done().join("a-b.signal").is_file(), "done/a-b.signal must exist");
}
