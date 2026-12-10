// Bounded claim: drain_available(limit) / drain_available_for_stream(stream, limit)
// take at most `limit` pending jobs, oldest HLC first, so a deep backlog is
// claimed in passes. A process that stops mid-backlog has claimed only the
// passes it ran; every other job is still "new".

use std::path::PathBuf;

use queuekit::{HLC, Job, JobId, QueueBackend, StreamId};
use serde_json::Map;

fn make_job(i: u64, stream: &str) -> Job {
    Job {
        id: JobId(format!("job-{:05}-{}", i, stream)),
        stream_id: StreamId(stream.to_string()),
        submitted_at: HLC {
            physical_time: 1_700_000_000_000 + i as i64,
            logical_count: 0,
            node_id: 1,
        },
        priority: 50,
        payload: b"payload".to_vec(),
        extensions: Map::new(),
    }
}

#[cfg(feature = "persistencekit")]
mod pk {
    use super::*;
    use std::sync::Arc;
    use persistence_kit::inmemory::InMemoryStorage;
    use persistence_kit::{BackendConfiguration, EstateConfiguration};
    use queuekit::job::ObservationStatus;
    use queuekit::persistencekit::PersistenceKitBackend;

    fn make_backend() -> PersistenceKitBackend {
        let cfg = EstateConfiguration::new(uuid::Uuid::new_v4(), BackendConfiguration::InMemory);
        let storage = Arc::new(InMemoryStorage::new(cfg));
        PersistenceKitBackend::open_schema(storage.as_ref()).expect("open_schema");
        PersistenceKitBackend::new(storage)
    }

    /// 1,803 new jobs are claimed in passes of at most the limit, in HLC
    /// order across passes, and every job ends done. The limit (901) is
    /// above the 900-value IN chunk (IN_LIST_CHUNK_SIZE,
    /// packages/kits/PersistenceKit/rust/src/in_list.rs:25), so each full pass
    /// spans two chunks; 1,803 jobs make two full passes and a short last
    /// one.
    // slow: Limit 901 crosses the 900-id claim IN_LIST_CHUNK_SIZE (packages/kits/PersistenceKit/rust/src/in_list.rs:25); 1,803 jobs gives two full passes plus one.
    // Its cost is PersistenceKit InMemory (whole-state clone per transaction, inmemory.rs:813; linear IN-list checks per candidate row, inmemory.rs:2045), reported to that lane (QueueKit NOTE #9667).
    #[test]
    fn jobs_claim_in_bounded_passes_in_hlc_order() {
        let backend = make_backend();
        let limit = 901;
        // Written in reverse so storage order differs from HLC order.
        let jobs: Vec<Job> = (0..1_803u64).rev().map(|i| make_job(i, "encode")).collect();
        backend.write_batch(&jobs).expect("write_batch");

        let mut seen: Vec<i64> = Vec::new();
        let mut passes = 0;
        loop {
            let batch = backend.drain_available(limit).expect("claim");
            if batch.is_empty() {
                break;
            }
            passes += 1;
            assert!(batch.len() <= limit);
            seen.extend(batch.iter().map(|(j, _)| j.submitted_at.physical_time));
            backend
                .complete_session(&batch[0].1, ObservationStatus::Done)
                .expect("complete_session");
        }
        assert_eq!(passes, 3);
        assert_eq!(seen.len(), 1_803);
        let mut sorted = seen.clone();
        sorted.sort();
        assert_eq!(seen, sorted);
        assert_eq!(backend.pending_count().unwrap(), 0);
        assert_eq!(backend.in_flight_count().unwrap(), 0);
    }

    /// The stream-scoped claim honours the limit, takes the stream's oldest
    #[test]
    fn stream_claim_is_bounded_and_oldest_first() {
        let backend = make_backend();
        for i in 0..50u64 {
            backend
                .write(&make_job(i, if i % 2 == 0 { "a" } else { "b" }))
                .unwrap();
        }
        let a = StreamId("a".to_string());
        let first = backend.drain_available_for_stream(&a, 10).unwrap();
        assert_eq!(first.len(), 10);
        let times: Vec<i64> = first.iter().map(|(j, _)| j.submitted_at.physical_time).collect();
        let expected: Vec<i64> = (0..10).map(|i| 1_700_000_000_000 + i * 2).collect();
        assert_eq!(times, expected);
        assert!(first.iter().all(|(j, _)| j.stream_id == a));
        assert_eq!(backend.pending_count_for_stream(&a).unwrap(), 15);
        assert_eq!(
            backend.pending_count_for_stream(&StreamId("b".to_string())).unwrap(),
            25
        );
    }

    /// A process that stops after one pass has claimed one batch; the rest of
    /// the backlog is still "new", and reclaiming the batch returns it to new.
    #[test]
    fn stopped_process_loses_at_most_one_batch() {
        let backend = make_backend();
        let jobs: Vec<Job> = (0..30u64).map(|i| make_job(i, "encode")).collect();
        backend.write_batch(&jobs).unwrap();
        let held = backend.drain_available(10).unwrap();
        assert_eq!(held.len(), 10);
        // "Stop": nothing further runs. Only the held batch is in flight.
        assert_eq!(backend.in_flight_count().unwrap(), 10);
        assert_eq!(backend.pending_count().unwrap(), 20);
        let reclaimed = backend
            .reclaim_in_flight_for_stream(&StreamId("encode".to_string()))
            .unwrap();
        assert_eq!(reclaimed, 10);
        assert_eq!(backend.pending_count().unwrap(), 30);
    }

    /// A zero limit claims nothing.
    #[test]
    fn zero_limit_claims_nothing() {
        let backend = make_backend();
        backend.write(&make_job(1, "encode")).unwrap();
        assert!(backend.drain_available(0).unwrap().is_empty());
        assert_eq!(backend.pending_count().unwrap(), 1);
    }
}

mod fs_tests {
    use super::*;
    use queuekit::FilesystemBackend;

    /// The filesystem backend honours the limit in HLC (file name) order.
    #[test]
    fn filesystem_claim_is_bounded() {
        let path: PathBuf =
            std::env::temp_dir().join(format!("queuekit-bounded-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&path).unwrap();
        let backend = FilesystemBackend::new(&path, 1).unwrap();
        for i in 0..60u64 {
            backend.write(&make_job(i, "encode")).unwrap();
        }
        let first = backend.drain_available(25).unwrap();
        assert_eq!(first.len(), 25);
        let times: Vec<i64> = first.iter().map(|(j, _)| j.submitted_at.physical_time).collect();
        let expected: Vec<i64> = (0..25).map(|i| 1_700_000_000_000 + i).collect();
        assert_eq!(times, expected);
        assert_eq!(backend.pending_count().unwrap(), 35);
        let rest = backend
            .drain_available_for_stream(&StreamId("encode".to_string()), 100)
            .unwrap();
        assert_eq!(rest.len(), 35);
        assert_eq!(backend.pending_count().unwrap(), 0);
        let _ = std::fs::remove_dir_all(&path);
    }
}
