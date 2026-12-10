//! PostgreSQL nil-start registration (S-91): the shared declaration view that
//! `PostgresStorage::schema` holds after a first open which runs pending hops for
//! a kit with no registered declaration. Nil start means no registered declaration,
//! not necessarily an absent persisted migration ledger: the fixtures in `target_support.rs` and
//! `open_support.rs` use older physical tables and a ledger without an in-memory declaration.
//!
//! The view takes its kit id, version, indices and migrations from the kit's
//! target declaration. Its tables come from the committed view, so a hop that fails
//! after an earlier hop committed keeps the columns that the committed hops
//! produced (S-89). `apply_schema_locked` publishes the view after each commit.
//!
//! Each test runs on a fresh database that it creates and drops. The server
//! comes from `PERSISTENCEKIT_PG_URL`. The decision rule lives in
//! `persistence_kit::pg_test_support`, re-exported as `common::pg_base_url`:
//! without the URL a test fails when `POSTGRES_TEST_REQUIRED` is "1", and
//! otherwise prints a skip line and returns without asserting (cargo counts
//! that return as passed). The fresh-database guard is
//! `persistence_kit::pg_test_support::TestDatabase`, also re-exported by
//! `tests/common`, which this file includes by path.
//!
//! The estate's older `records` table is created before the open for the failing
//! case. A fresh instance can hold an older table on disk, and the position-zero
//! seed reads its physical columns (see the seed comment in `apply_schema_locked`).
//! Without it, `records` would carry the whole target layout from the first hop,
//! and the committed view could not show the layout of an intermediate hop.

#[path = "../../tests/common/mod.rs"]
mod common;

mod failed_second_hop_tests;
mod open_support;
mod target_support;
mod two_hop_open_tests;
