// Identifier length limit (QUEUEKIT_SPEC § 6 "Invalid identifier",
// QUEUEKIT_INTERFACE § 2).
//
// (177) UTF-8 bytes are refused at write, by every backend, before any storage
// `MAX_STREAM_ID_UTF8_BYTES` (176). The bound is what the Filesystem backend's
// claim name, at the widest HLC the type allows, leaves under NAME_MAX, so a
// job the drain or the lease cannot name never enters the queue.

use std::path::PathBuf;

use queuekit::{
    sortable_hlc, FilesystemBackend, Job, JobId, QueueBackend, QueueError, StreamId, HLC,
    MAX_CLAIM_IDENTIFIER_UTF8_BYTES, MAX_STREAM_ID_UTF8_BYTES,
};
use serde_json::Map;

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!("queuekit-idlimit-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&path).expect("create temp dir");
        TempDir { path }
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

/// The widest HLC the field types allow: `{:016}` of `i64::MIN` is 20
/// characters, `{:08}` of `i32::MIN` is 11, and the node id renders unsigned
/// at 10, so the sortable HLC is 43 characters, not the 36 a clock value
/// renders at.
const WIDEST_HLC: HLC = HLC { physical_time: i64::MIN, logical_count: i32::MIN, node_id: -1 };
const CLOCK_HLC: HLC = HLC { physical_time: 1, logical_count: 0, node_id: 1 };

fn job(stream: &str, id: &str, at: HLC) -> Job {
    Job {
        id: JobId(id.to_string()),
        stream_id: StreamId(stream.to_string()),
        submitted_at: at,
        priority: 50,
        payload: b"p".to_vec(),
        extensions: Map::new(),
    }
}

fn fresh_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()
}

/// id.
fn over_limit_stream() -> String {
    "s".repeat(MAX_STREAM_ID_UTF8_BYTES + 1)
}

/// combined bound.
fn over_limit_job_id() -> String {
    "j".repeat(MAX_CLAIM_IDENTIFIER_UTF8_BYTES - 6 + 1)
}

fn assert_invalid<T: std::fmt::Debug>(result: Result<T, QueueError>, what: &str) {
    match result {
        Err(QueueError::InvalidIdentifier(_)) => {}
        other => panic!("{what}: expected InvalidIdentifier, got {other:?}"),
    }
}

// ---------------------------------------------------------------------------
// The limit itself
// ---------------------------------------------------------------------------

/// 177 is what the claim name `claim/<32 hex>-<HLC>-<stream>-<job id>` leaves
/// of NAME_MAX (255) at the widest HLC; the lease temp name of the longest
#[test]
fn bound_is_the_claim_name_budget() {
    assert_eq!(MAX_CLAIM_IDENTIFIER_UTF8_BYTES, 177);
    assert_eq!(MAX_STREAM_ID_UTF8_BYTES, 176);
    let hlc_len = sortable_hlc(&WIDEST_HLC).len();
    assert_eq!(hlc_len, 43);
    assert_eq!(33 + hlc_len + 2 + MAX_CLAIM_IDENTIFIER_UTF8_BYTES, 255);
    // `.<stream>.drain.lease.tmp.pid-<10-digit pid>-<36-char UUID>`.
    let lease_temp = 1 + MAX_STREAM_ID_UTF8_BYTES + ".drain.lease.tmp.".len() + "pid-".len() + 10 + 1 + 36;
    assert_eq!(lease_temp, 245);
    assert!(lease_temp <= 255);
}

// ---------------------------------------------------------------------------
// GeniusLocusKit's lane centroid checkpoint id
// ---------------------------------------------------------------------------

const CENTROID_STREAM: &str = "p05-container-centroids";

/// Two lane centroid checkpoint ids: `"lane:"` plus a 64-character sha256
/// hex, 69 bytes each.
fn centroid_ids() -> (String, String) {
    (format!("lane:{}", "0123456789abcdef".repeat(4)), format!("lane:{}", "fedcba9876543210".repeat(4)))
}

/// checkpoint id is accepted at `write` and `write_batch`, and the Filesystem
/// backend drains it at the widest HLC.
#[test]
fn filesystem_accepts_centroid_checkpoint_job_id() {
    let dir = TempDir::new();
    let fs = FilesystemBackend::new(&dir.path, 1).unwrap();
    let (first, second) = centroid_ids();
    assert_eq!(first.len(), 69);
    fs.write(&job(CENTROID_STREAM, &first, WIDEST_HLC)).unwrap();
    assert_eq!(fs.write_batch(&[job(CENTROID_STREAM, &second, WIDEST_HLC)]).unwrap(), 1);
    let mut drained: Vec<String> = fs
        .drain_available_for_stream(&StreamId(CENTROID_STREAM.into()), 10)
        .unwrap()
        .into_iter()
        .map(|(j, _)| j.id.0)
        .collect();
    drained.sort();
    assert_eq!(drained, vec![first, second]);
    assert_eq!(fs.pending_count().unwrap(), 0);
}

// ---------------------------------------------------------------------------
// Filesystem backend
// ---------------------------------------------------------------------------

#[test]
fn filesystem_write_refuses_stream_over_limit() {
    let dir = TempDir::new();
    let fs = FilesystemBackend::new(&dir.path, 1).unwrap();
    assert_invalid(fs.write(&job(&over_limit_stream(), &fresh_id(), CLOCK_HLC)), "write");
    assert_eq!(fs.pending_count().unwrap(), 0);
}

/// The bound counts UTF-8 bytes, not characters: 88 two-byte scalars and a
/// 2-byte job id are 178 bytes and are refused although they are only 90
/// characters.
#[test]
fn filesystem_write_counts_utf8_bytes() {
    let dir = TempDir::new();
    let fs = FilesystemBackend::new(&dir.path, 1).unwrap();
    let wide = "\u{00E9}".repeat(88);
    assert_invalid(fs.write(&job(&wide, "jj", CLOCK_HLC)), "write");
    assert_eq!(fs.pending_count().unwrap(), 0);
}

#[test]
fn filesystem_write_refuses_job_id_over_limit() {
    let dir = TempDir::new();
    let fs = FilesystemBackend::new(&dir.path, 1).unwrap();
    assert_invalid(fs.write(&job("encode", &over_limit_job_id(), CLOCK_HLC)), "write");
    assert_eq!(fs.pending_count().unwrap(), 0);
}

/// A batch with one over-limit job writes nothing: every job is checked
/// before the first file is created.
#[test]
fn filesystem_write_batch_refuses_before_any_file() {
    let dir = TempDir::new();
    let fs = FilesystemBackend::new(&dir.path, 1).unwrap();
    let batch = [job("encode", &fresh_id(), CLOCK_HLC), job(&over_limit_stream(), &fresh_id(), CLOCK_HLC)];
    assert_invalid(fs.write_batch(&batch), "write_batch");
    assert_eq!(fs.pending_count().unwrap(), 0);
}

/// S + J = 178 at the widest HLC is refused at `write` and `write_batch`.
#[test]
fn filesystem_refuses_one_byte_over_the_bound() {
    let dir = TempDir::new();
    let fs = FilesystemBackend::new(&dir.path, 1).unwrap();
    let over = job(&"s".repeat(89), &"a".repeat(89), WIDEST_HLC);
    assert_invalid(fs.write(&over), "write");
    assert_invalid(fs.write_batch(std::slice::from_ref(&over)), "write_batch");
    assert_eq!(fs.pending_count().unwrap(), 0);
}

/// S + J = 177, stamped with the widest HLC, writes and then drains through
/// both claim paths: the claim name is exactly 255 bytes, NAME_MAX.
#[test]
fn filesystem_at_the_bound_writes_and_drains() {
    let dir = TempDir::new();
    let fs = FilesystemBackend::new(&dir.path, 1).unwrap();
    let stream = "s".repeat(89);
    let first = job(&stream, &"a".repeat(88), WIDEST_HLC);
    let second = job(&stream, &"b".repeat(88), WIDEST_HLC);
    assert_eq!(stream.len() + first.id.0.len(), MAX_CLAIM_IDENTIFIER_UTF8_BYTES);
    fs.write(&first).unwrap();
    assert_eq!(fs.write_batch(std::slice::from_ref(&second)).unwrap(), 1);
    let all = fs.drain_available(1).unwrap();
    assert_eq!(all.iter().map(|(j, _)| j.id.clone()).collect::<Vec<_>>(), vec![first.id.clone()]);
    let scoped = fs.drain_available_for_stream(&StreamId(stream.clone()), 10).unwrap();
    assert_eq!(scoped.iter().map(|(j, _)| j.id.clone()).collect::<Vec<_>>(), vec![second.id.clone()]);
    assert_eq!(fs.pending_count().unwrap(), 0);
}

// ---------------------------------------------------------------------------
// PersistenceKit backend and the drain lease
// ---------------------------------------------------------------------------

#[cfg(feature = "persistencekit")]
mod persistencekit {
    use super::*;
    use persistence_kit::inmemory::InMemoryStorage;
    use persistence_kit::{BackendConfiguration, EstateConfiguration};
    use queuekit::{PersistenceKitBackend, QueueCheckpointStore, QueueKit};
    use std::sync::Arc;

    fn make_backend() -> PersistenceKitBackend {
        let storage = Arc::new(InMemoryStorage::new(EstateConfiguration::new(
            uuid::Uuid::new_v4(),
            BackendConfiguration::InMemory,
        )));
        PersistenceKitBackend::open_schema(storage.as_ref()).unwrap();
        PersistenceKitBackend::new(storage)
    }

    /// id, through `write` and `write_batch`. Nothing is stored.
    #[test]
    fn persistencekit_refuses_every_invalid_identifier_class() {
        let pk = make_backend();
        for bad in ["", ".", "..", "a/b", "a\\b", "a\u{0}b", "a\u{1F}b", "a\u{7F}b"] {
            for candidate in [job(bad, &fresh_id(), CLOCK_HLC), job("encode", bad, CLOCK_HLC)] {
                assert_invalid(pk.write(&candidate), &format!("write {candidate:?}"));
                let batch = [job("encode", &fresh_id(), CLOCK_HLC), candidate.clone()];
                assert_invalid(pk.write_batch(&batch), &format!("write_batch {candidate:?}"));
            }
        }
        assert_eq!(pk.pending_count().unwrap(), 0);
    }

    #[test]
    fn persistencekit_accepts_centroid_checkpoint_job_id() {
        let pk = make_backend();
        let (first, second) = centroid_ids();
        pk.write(&job(CENTROID_STREAM, &first, CLOCK_HLC)).unwrap();
        assert_eq!(pk.write_batch(&[job(CENTROID_STREAM, &second, CLOCK_HLC)]).unwrap(), 1);
        let mut drained: Vec<String> = pk
            .drain_available_for_stream(&StreamId(CENTROID_STREAM.into()), 10)
            .unwrap()
            .into_iter()
            .map(|(j, _)| j.id.0)
            .collect();
        drained.sort();
        assert_eq!(drained, vec![first, second]);
    }

    /// PersistenceKit builds no file name from an id but applies the same
    /// combined bound, so a job is valid on every backend or on none.
    #[test]
    fn persistencekit_refuses_over_limit_stream_and_job_id() {
        let pk = make_backend();
        for candidate in [
            job(&over_limit_stream(), &fresh_id(), CLOCK_HLC),
            job("encode", &over_limit_job_id(), CLOCK_HLC),
            job(&"s".repeat(89), &"a".repeat(89), CLOCK_HLC),
        ] {
            assert_invalid(pk.write(&candidate), "write");
            let batch = [job("encode", &fresh_id(), CLOCK_HLC), candidate.clone()];
            assert_invalid(pk.write_batch(&batch), "write_batch");
        }
        assert_eq!(pk.pending_count().unwrap(), 0);
    }

    #[test]
    fn persistencekit_at_the_bound_writes_and_drains() {
        let pk = make_backend();
        let stream = "s".repeat(89);
        let at_limit = job(&stream, &"a".repeat(88), CLOCK_HLC);
        pk.write(&at_limit).unwrap();
        let drained = pk.drain_available_for_stream(&StreamId(stream), 10).unwrap();
        assert_eq!(drained.iter().map(|(j, _)| j.id.clone()).collect::<Vec<_>>(), vec![at_limit.id]);
    }

    /// A SQLite estate's checkpoint store; its lease file lives beside the
    /// database in `dir`.
    fn sqlite_checkpoints(dir: &TempDir) -> QueueCheckpointStore {
        let storage = Arc::new(
            persistence_kit::SqliteStorage::new(EstateConfiguration::new(
                uuid::Uuid::new_v4(),
                BackendConfiguration::Sqlite {
                    path: dir.path.join("queue.sqlite").to_string_lossy().into_owned(),
                    busy_timeout_secs: 5.0,
                },
            ))
            .unwrap(),
        );
        PersistenceKitBackend::open_schema(storage.as_ref()).unwrap();
        QueueCheckpointStore::new(&QueueKit::new(PersistenceKitBackend::new(storage))).unwrap()
    }

    /// Over `MAX_STREAM_ID_UTF8_BYTES` (a 177-byte stream),
    /// `acquire_drain_lease` returns `InvalidIdentifier`; it does not return
    /// `Ok(None)`, which callers read as "another drainer holds it".
    #[test]
    fn drain_lease_refuses_over_limit_stream_with_an_error() {
        let dir = TempDir::new();
        let store = sqlite_checkpoints(&dir);
        assert_invalid(store.acquire_drain_lease(&StreamId(over_limit_stream())).map(|l| l.is_some()), "over limit");
        assert_invalid(store.acquire_drain_lease(&StreamId("a/b".into())).map(|l| l.is_some()), "path separator");
    }

    /// A 176-byte stream, the longest a write can carry, takes the lease.
    #[test]
    fn drain_lease_acquires_a_stream_at_the_limit() {
        let dir = TempDir::new();
        let store = sqlite_checkpoints(&dir);
        let stream = "s".repeat(MAX_STREAM_ID_UTF8_BYTES);
        let lease = store.acquire_drain_lease(&StreamId(stream.clone())).unwrap();
        assert!(lease.is_some());
        assert!(dir.path.join(format!("{stream}.drain.lease")).exists());
    }
}
