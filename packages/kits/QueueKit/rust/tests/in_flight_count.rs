// in_flight_count.rs — the in-flight COUNT probes agree with the in-flight
// LISTING for a queue holding several streams and several statuses. Depth
// probes polled in a loop (the reindex backfill's backpressure wait) rely on
// the count to avoid decoding every in-flight row.
//
// Success criteria:
//   1. `in_flight_count` equals `in_flight().len()`;
//   2. `in_flight_count_for_stream` equals the listing filtered to the stream;
//   3. "new" and "done" jobs are never counted;
//   5. the QueueKit facade routes to the backend counts.

use persistence_kit::inmemory::InMemoryStorage;
use persistence_kit::{BackendConfiguration, EstateConfiguration};
use queuekit::persistencekit::PersistenceKitBackend;
use queuekit::{Job, JobId, ObservationStatus, QueueBackend, QueueKit, StreamId, HLC};
use serde_json::Map;
use std::sync::Arc;

fn make_job(seq: u64, stream: &str) -> Job {
    Job {
        id: JobId(format!("job-{:04}-{}", seq, stream)),
        stream_id: StreamId(stream.to_string()),
        submitted_at: HLC {
            physical_time: 1_700_000_000_000 + seq as i64,
            logical_count: 0,
            node_id: 1,
        },
        priority: 50,
        payload: format!("payload-{}", seq).into_bytes(),
        extensions: Map::new(),
    }
}

fn make_backend() -> PersistenceKitBackend {
    let cfg = EstateConfiguration::new(uuid::Uuid::new_v4(), BackendConfiguration::InMemory);
    let storage = Arc::new(InMemoryStorage::new(cfg));
    PersistenceKitBackend::open_schema(storage.as_ref()).expect("open_schema");
    PersistenceKitBackend::new(storage)
}

fn mixed_queue() -> PersistenceKitBackend {
    let backend = make_backend();
    let mut seq = 0u64;
    let mut next = || {
        seq += 1;
        seq
    };
    for _ in 0..4 {
        backend.write(&make_job(next(), "encode")).unwrap();
    }
    for _ in 0..2 {
        backend.write(&make_job(next(), "import")).unwrap();
    }
    let claimed = backend.drain_available(100_000).unwrap();
    let first_encode = claimed
        .iter()
        .find(|(j, _)| j.stream_id.0 == "encode")
        .map(|(j, _)| j.id.clone())
        .unwrap();
    backend
        .complete(&first_encode, ObservationStatus::Done, Vec::new())
        .unwrap();
    for _ in 0..2 {
        backend.write(&make_job(next(), "encode")).unwrap();
    }
    backend.write(&make_job(next(), "import")).unwrap();
    backend
}

#[test]
fn counts_equal_listing_for_mixed_status_mixed_stream_queue() {
    let backend = mixed_queue();
    let listed = backend.in_flight().unwrap();
    assert_eq!(listed.len(), 5);
    assert_eq!(backend.in_flight_count().unwrap(), listed.len());
    for name in ["encode", "import"] {
        let stream = StreamId(name.to_string());
        let expected = listed.iter().filter(|j| j.stream_id == stream).count();
        assert_eq!(backend.in_flight_count_for_stream(&stream).unwrap(), expected);
    }
    assert_eq!(
        backend
            .in_flight_count_for_stream(&StreamId("encode".to_string()))
            .unwrap(),
        3
    );
    assert_eq!(
        backend
            .in_flight_count_for_stream(&StreamId("import".to_string()))
            .unwrap(),
        2
    );
}

#[test]
fn unknown_stream_counts_zero() {
    let backend = mixed_queue();
    assert_eq!(
        backend
            .in_flight_count_for_stream(&StreamId("dreaming".to_string()))
            .unwrap(),
        0
    );
}

#[test]
fn facade_routes_to_backend_counts() {
    let queue = QueueKit::new(mixed_queue());
    assert_eq!(queue.in_flight_count().unwrap(), 5);
    assert_eq!(
        queue
            .in_flight_count_for_stream(&StreamId("encode".to_string()))
            .unwrap(),
        3
    );
}
