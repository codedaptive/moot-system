// newest_submitted_at: the greatest submit HLC among a stream's pending and in-flight
// jobs, None when it has none; a plain read that moves nothing. Twin of Swift's
// NewestSubmittedAtTests. The PersistenceKit cases need the "persistencekit" feature;
// the trait-default case runs in every build.

use std::any::Any;

use queuekit::backend::WatchHandler;
use queuekit::{ArtifactRef, Job, JobId, ObservationStatus, QueueBackend, QueueError, SessionId, StreamId, HLC};

/// Implements only the required methods, so `newest_submitted_at` is the trait default.
struct RequiredOnly;

impl QueueBackend for RequiredOnly {
    fn write(&self, _job: &Job) -> Result<(), QueueError> { Ok(()) }
    fn drain_available(&self, _limit: usize) -> Result<Vec<(Job, SessionId)>, QueueError> { Ok(Vec::new()) }
    fn complete(&self, _id: &JobId, _s: ObservationStatus, _a: Vec<ArtifactRef>) -> Result<(), QueueError> { Ok(()) }
    fn in_flight(&self) -> Result<Vec<Job>, QueueError> { Ok(Vec::new()) }
    fn completed(&self, _s: Option<&StreamId>) -> Result<Vec<Job>, QueueError> { Ok(Vec::new()) }
    fn pending_count(&self) -> Result<usize, QueueError> { Ok(0) }
    fn drain_available_for_stream(&self, _s: &StreamId, _l: usize) -> Result<Vec<(Job, SessionId)>, QueueError> {
        Ok(Vec::new())
    }
    fn watch(&self, _handler: WatchHandler) -> Result<(), QueueError> { Ok(()) }
    fn as_any(&self) -> &dyn Any { self }
}

#[test]
fn newest_submitted_at_default_is_backend_unavailable() {
    let result = RequiredOnly.newest_submitted_at(&StreamId("s".into()));
    assert!(matches!(result, Err(QueueError::BackendUnavailable(_))), "got {result:?}");
}

#[cfg(feature = "persistencekit")]
mod pk {
    use super::*;
    use persistence_kit::inmemory::InMemoryStorage;
    use persistence_kit::{BackendConfiguration, EstateConfiguration};
    use queuekit::persistencekit::PersistenceKitBackend;
    use serde_json::Map;
    use std::sync::Arc;

    fn job(id: &str, stream: &str, at: HLC) -> Job {
        Job {
            id: JobId(id.into()),
            stream_id: StreamId(stream.into()),
            submitted_at: at,
            priority: 50,
            payload: b"p".to_vec(),
            extensions: Map::new(),
        }
    }

    fn backend() -> PersistenceKitBackend {
        let cfg = EstateConfiguration::new(uuid::Uuid::new_v4(), BackendConfiguration::InMemory);
        let storage = Arc::new(InMemoryStorage::new(cfg));
        PersistenceKitBackend::open_schema(storage.as_ref()).expect("open_schema");
        PersistenceKitBackend::new(storage)
    }

    fn a() -> StreamId { StreamId("a".into()) }

    fn claim_a(b: &PersistenceKitBackend) { b.drain_available_for_stream(&a(), 100).unwrap(); }

    #[test]
    fn newest_submitted_at_reads_pending_and_in_flight_of_the_stream() {
        type Setup = fn(&PersistenceKitBackend);
        let rows: [(&str, Setup, Option<HLC>); 8] = [
            ("empty stream", |_| {}, None),
            ("new only", |b| {
                b.write(&job("j1", "a", HLC::new(100, 0, 1))).unwrap();
                b.write(&job("j2", "a", HLC::new(300, 2, 1))).unwrap();
                b.write(&job("j3", "a", HLC::new(300, 1, 9))).unwrap();
            }, Some(HLC::new(300, 2, 1))),
            ("cur only", |b| {
                b.write(&job("j1", "a", HLC::new(200, 0, 1))).unwrap();
                claim_a(b);
            }, Some(HLC::new(200, 0, 1))),
            ("both, max in new", |b| {
                b.write(&job("j1", "a", HLC::new(200, 0, 1))).unwrap();
                claim_a(b);
                b.write(&job("j2", "a", HLC::new(500, 0, 1))).unwrap();
            }, Some(HLC::new(500, 0, 1))),
            ("both, max in cur", |b| {
                b.write(&job("j1", "a", HLC::new(500, 0, 2))).unwrap();
                claim_a(b);
                b.write(&job("j2", "a", HLC::new(500, 0, 1))).unwrap();
            }, Some(HLC::new(500, 0, 2))),
            ("tie on time and count, node_id compared signed", |b| {
                b.write(&job("j1", "a", HLC::new(700, 3, -1))).unwrap();
                b.write(&job("j2", "a", HLC::new(700, 3, 1))).unwrap();
            }, Some(HLC::new(700, 3, 1))),
            ("another stream's newer job ignored", |b| {
                b.write(&job("j1", "a", HLC::new(200, 0, 1))).unwrap();
                b.write(&job("j2", "b", HLC::new(900, 0, 1))).unwrap();
            }, Some(HLC::new(200, 0, 1))),
            ("a done job ignored", |b| {
                b.write(&job("j1", "a", HLC::new(900, 0, 1))).unwrap();
                claim_a(b);
                b.complete(&JobId("j1".into()), ObservationStatus::Done, Vec::new()).unwrap();
                b.write(&job("j2", "a", HLC::new(200, 0, 1))).unwrap();
            }, Some(HLC::new(200, 0, 1))),
        ];
        let mut failures = Vec::new();
        for (name, setup, expected) in rows {
            let b = backend();
            setup(&b);
            match b.newest_submitted_at(&a()) {
                Ok(got) if got == expected => {}
                other => failures.push(format!("{name}: expected Ok({expected:?}), got {other:?}")),
            }
        }
        assert!(failures.is_empty(), "{}", failures.join("\n"));
    }

    #[test]
    fn newest_submitted_at_moves_nothing() {
        let b = backend();
        b.write(&job("j1", "a", HLC::new(100, 0, 1))).unwrap();
        claim_a(&b);
        b.write(&job("j2", "a", HLC::new(200, 0, 1))).unwrap();
        b.write(&job("j3", "a", HLC::new(300, 0, 1))).unwrap();
        let ids = |b: &PersistenceKitBackend| -> Vec<String> {
            b.live_jobs(&a()).unwrap().into_iter().map(|j| j.id.0).collect()
        };
        let before = ids(&b);

        assert_eq!(b.newest_submitted_at(&a()).unwrap(), Some(HLC::new(300, 0, 1)));

        assert_eq!(b.pending_count_for_stream(&a()).unwrap(), 2);
        assert_eq!(b.in_flight_count_for_stream(&a()).unwrap(), 1);
        assert_eq!(ids(&b), before);
        assert_eq!(before, vec!["j2", "j3", "j1"]);
        assert_eq!(b.drain_available_for_stream(&a(), 100).unwrap().len(), 2);
    }
}
