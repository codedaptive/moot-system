// The integration-group test executable for the crate (run with GROUP=integration): tests that
// open a real SQLite store or touch the file system. Every file in this directory is a module of
// this program instead of its own statically linked executable, so a change relinks one program,
// not one per file. Run one file's tests with a name filter:
// `CARGO_TEST_ARGS="--test integration <module>::"`. A new test file is added here as
// `mod <file>;`; autotests is off in the manifest, so a file that is not listed does not run.
//
// Process-wide state: `conformance` touches the Intellectus installed sink and enabled flag,
// and holds its own INTELLECTUS_TEST_LOCK around each such test. `sink_tests` sets a global
// panic hook only in its child process, which runs one test. `linked_sqlite_engine_tests` reads
// only the linked SQLite engine's version on private in-memory connections; `lifecycle`,
// `open_migration_race_tests`, `seed_race_tests`, and `timestamp_millisecond_tests` use only
// their own temporary store files.
// If a second file ever touches Intellectus, move the lock into a shared
// `tests/integration/serial/mod.rs` and take it from both files.

mod conformance;
mod lifecycle;
mod linked_sqlite_engine_tests;
mod open_migration_race_tests;
mod seed_race_tests;
mod sink_tests;
mod timestamp_millisecond_tests;
mod vendored_define;
