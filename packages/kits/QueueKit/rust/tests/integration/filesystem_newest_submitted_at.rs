// newest_submitted_at over FilesystemBackend in a temp maildir: the greatest submit HLC
// among the stream's jobs in new/, claim/ and cur/, None when it has none; done/ and
// other streams are not read, and nothing moves. Twin of Swift's
// FilesystemNewestSubmittedAtTests.

use std::path::{Path, PathBuf};

use queuekit::{filename_for_job, FilesystemBackend, Job, JobId, ObservationStatus, QueueBackend, StreamId, HLC};

struct TempDir {
    path: PathBuf,
}

impl TempDir {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!("queuekit-newest-submitted-at-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&path).expect("create temp dir");
        Self { path }
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

fn job(id: &str, stream: &str, at: HLC) -> Job {
    Job {
        id: JobId(id.into()),
        stream_id: StreamId(stream.into()),
        submitted_at: at,
        priority: 50,
        payload: b"p".to_vec(),
        extensions: serde_json::Map::new(),
    }
}

fn a() -> StreamId { StreamId("a".into()) }

fn write(b: &FilesystemBackend, j: &Job) { b.write(j).expect("write"); }

fn claim_a(b: &FilesystemBackend) { b.drain_available_for_stream(&a(), 100).expect("claim"); }

/// Moves a written job from new/ into claim/, as the first claim rename leaves it.
fn strand_in_claim(root: &Path, j: &Job) {
    let name = filename_for_job(j);
    std::fs::rename(root.join("new").join(&name), root.join("claim").join(format!("0123456789abcdef0123456789abcdef-{name}")))
        .expect("move to claim/");
}

#[test]
fn filesystem_newest_submitted_at_reads_new_claim_and_cur_of_the_stream() {
    type Setup = fn(&FilesystemBackend, &Path);
    let rows: [(&str, Setup, Option<HLC>); 8] = [
        ("empty stream", |_, _| {}, None),
        ("new only", |b, _| {
            write(b, &job("j1", "a", HLC::new(100, 0, 1)));
            write(b, &job("j2", "a", HLC::new(300, 2, 1)));
            write(b, &job("j3", "a", HLC::new(300, 1, 9)));
        }, Some(HLC::new(300, 2, 1))),
        ("cur only", |b, _| {
            write(b, &job("j1", "a", HLC::new(200, 0, 1)));
            claim_a(b);
        }, Some(HLC::new(200, 0, 1))),
        ("claim only", |b, root| {
            let j = job("j1", "a", HLC::new(400, 0, 1));
            write(b, &j);
            strand_in_claim(root, &j);
        }, Some(HLC::new(400, 0, 1))),
        ("both, max in new", |b, _| {
            write(b, &job("j1", "a", HLC::new(200, 0, 1)));
            claim_a(b);
            write(b, &job("j2", "a", HLC::new(500, 0, 1)));
        }, Some(HLC::new(500, 0, 1))),
        ("both, max in cur", |b, _| {
            write(b, &job("j1", "a", HLC::new(500, 0, 2)));
            claim_a(b);
            write(b, &job("j2", "a", HLC::new(500, 0, 1)));
        }, Some(HLC::new(500, 0, 2))),
        ("another stream's newer job ignored", |b, _| {
            write(b, &job("j1", "a", HLC::new(200, 0, 1)));
            write(b, &job("j2", "b", HLC::new(900, 0, 1)));
        }, Some(HLC::new(200, 0, 1))),
        ("a done job ignored", |b, _| {
            write(b, &job("j1", "a", HLC::new(900, 0, 1)));
            claim_a(b);
            b.complete(&JobId("j1".into()), ObservationStatus::Done, Vec::new()).expect("complete");
            write(b, &job("j2", "a", HLC::new(200, 0, 1)));
        }, Some(HLC::new(200, 0, 1))),
    ];
    let mut failures = Vec::new();
    for (name, setup, expected) in rows {
        let dir = TempDir::new();
        let b = FilesystemBackend::new(&dir.path, 1).expect("backend");
        setup(&b, &dir.path);
        match b.newest_submitted_at(&a()) {
            Ok(got) if got == expected => {}
            other => failures.push(format!("{name}: expected Ok({expected:?}), got {other:?}")),
        }
    }
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}

fn listing(root: &Path) -> Vec<String> {
    let mut names = Vec::new();
    for sub in ["new", "claim", "cur", "done"] {
        for entry in std::fs::read_dir(root.join(sub)).expect("list") {
            names.push(format!("{sub}/{}", entry.expect("entry").file_name().to_string_lossy()));
        }
    }
    names.sort();
    names
}

#[test]
fn filesystem_newest_submitted_at_moves_nothing() {
    let dir = TempDir::new();
    let b = FilesystemBackend::new(&dir.path, 1).expect("backend");
    write(&b, &job("j1", "a", HLC::new(100, 0, 1)));
    claim_a(&b);
    write(&b, &job("j2", "a", HLC::new(200, 0, 1)));
    write(&b, &job("j3", "a", HLC::new(300, 0, 1)));
    let before = listing(&dir.path);

    assert_eq!(b.newest_submitted_at(&a()).expect("read"), Some(HLC::new(300, 0, 1)));

    assert_eq!(listing(&dir.path), before);
    assert_eq!(before.len(), 3);
    assert_eq!(b.pending_count_for_stream(&a()).expect("pending"), 2);
    assert_eq!(b.in_flight_count_for_stream(&a()).expect("in flight"), 1);
    assert_eq!(b.drain_available_for_stream(&a(), 100).expect("drain").len(), 2);
}
