// One unit-test executable for the crate. Every file in this directory is a module of this
// program instead of its own statically linked executable, so a change relinks one
// program, not one per file, and the shared Rust cache holds one copy of the kit stack.
// Run one file's tests with a name filter: `CARGO_TEST_ARGS="<module>::"`. A new test
// file is added here as `mod <file>;`; autotests is off in the manifest, so a file that
// is not listed does not run. (The repo's Rust test shape: one test program
// per group per crate, as in GeniusLocusKit and CorpusKit; the integration group is
// `tests/integration/main.rs`.)

// The await-empty latch and pending_count depth probe run over FilesystemBackend.
mod await_drain;
// Snapshot latch regression tests run over PersistenceKitBackend with the persistencekit feature.
mod await_drain_snapshot;
mod bounded_claim;
mod boxed_forwarding;
mod checkpoint_probe;
mod checkpoints;
// Conformance against the shared QUEUEKIT test vectors.
mod conformance;
// Completion matches a job by its stored id, not by a file-name suffix, for ids containing '-'.
mod dashed_job_id;
mod identifier_length_limit;
mod identifier_validation;
mod in_flight_count;
// The newest submit HLC among a stream's pending and in-flight jobs; a read that moves nothing.
mod newest_submitted_at;
// Every Filesystem publish rename is no-replace: an occupied destination fails the call.
mod no_replace_publish;
// Tests for ToolName + allowlist, QueueKitSchema, PersistenceKitBackend round-trip, and
// QueueError variants. Compiled only with the "persistencekit" feature (the test-features
// list in Cargo.toml's [package.metadata.moot-test] supplies it to make test-one).
#[cfg(feature = "persistencekit")]
mod parity;
mod payload_decode_refusal;
mod purge_completed;
mod reclaim_in_flight;
mod release_jobs;
mod stream_scoped;
// A storage refusal on an undeclared table surfaces as QueueError, never an empty answer
// (S-205). Compiled only with the "persistencekit" feature.
#[cfg(feature = "persistencekit")]
mod undeclared_storage_refusal;
// Fail-closed drain tests: claim and handler errors end watch and poll_watch_loop.
mod watch_drain_errors;
// Contract tests for the evented (notify-backed) watch path and the poll fallback callable
// from within the evented build. Compiled only with the "watch" feature, which is default.
#[cfg(feature = "watch")]
mod watch_evented;
// Contract tests for the polling fallback path. The file's tests sit behind
// cfg(not(feature = "watch")), so they run only with --no-default-features --features filesystem.
mod watch_polling;
