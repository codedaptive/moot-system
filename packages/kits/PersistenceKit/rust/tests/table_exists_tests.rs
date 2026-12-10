//! `Storage::table_exists` on SQLite, PostgreSQL and InMemory, through the public
//! `Storage` API.
//!
//! The answer is a catalog question: `true` when a base table of that name is
//! present under the backend's read resolution, `false` otherwise. A view, an
//! index or a sequence of that name answers `false`. The answer does not depend
//! on the registry: a declared table that is physically absent answers `false`,
//! and a physically present undeclared table answers `true`.
//!
//! A refusal comes before any SQL or state access, and a refusal is never
//! reported as `false`. An invalid identifier is `InvalidIdentifier`. A name
//! under the reserved `_storagekit_` prefix is `InvalidQuery`. The prefix check
//! is ASCII case-insensitive on SQLite, which folds ASCII case on lookup, and
//! case-sensitive on PostgreSQL and InMemory.
//!
//! Cases with no InMemory form:
//! - A physical table no declaration names. InMemory has no raw DDL: its `Custom`
//!   operation is a no-op (`apply_operation` in `inmemory/apply_operation.rs`), so no undeclared
//!   table can exist there.
//! - A failed or closed connection. InMemory has no connection that can break.
//!
//! The `open_existing` cases are in `open_existing_tests/`.
//!
//! Test-support seams: the SQLite catalog-failure case calls
//! `SqliteStorage::fail_next_catalog_read_for_test`, which exists only under
//! `cfg(any(test, feature = "test-support"))`. The wrapper cases use the
//! test-support wrappers, so they are gated the same way.

mod minimal_conformer;
mod support;
mod support_assertions;

#[cfg(feature = "test-support")]
mod forwarding;
mod inmemory;
mod pg;
mod sqlite;
mod trait_default;

pub(crate) use minimal_conformer::MinimalConformer;
