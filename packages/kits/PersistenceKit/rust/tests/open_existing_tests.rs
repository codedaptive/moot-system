//! `Storage::open_existing` on SQLite, PostgreSQL and InMemory.
//!
//! `open_existing` is read-only registration. It validates a declaration
//! against an estate that already holds it, registers the declared layouts so
//! that reads decode by their declared type, and writes nothing persistent: no
//! DDL, no `_storagekit_*` table, no ledger, meta or audit write, and no
//! undo-log entry. Rolling back an enclosing transaction does not remove the
//! registration.
//!
//! Checks run in this order, and a refusal changes nothing:
//! 1. The frozen ledger: the kit's stored version must equal the declared
//!    version, else `frozen schema requires migration: <kit>`.
//! 2. Each declared table must be physically present, and each declared column
//!    present with the backend's native type, else `frozen schema is
//!    incomplete: <table>`. Extra physical columns and undeclared tables are
//!    accepted.
//! 3. A different kit's different layout for the same table. The Rust port has
//!    no cross-kit refusal on any path (Swift SQLite does), so `open_existing`
//!    registers under each backend's existing rule: SQLite keeps the first
//!    registration, PostgreSQL replaces it. Asserted on SQLite and PostgreSQL
//!    only, see `assert_cross_kit_registration_follows_the_backend_rule`.
//!
//! The legacy estate used by the read and drop cases is built the way a real one
//! is. A setup kit creates `legacy` with raw SQL and seeds one row. Kit `legacy`
//! is then stamped at version 3 with no declared table, so nothing registers
//! `legacy` until `open_existing` does.
//!
//! InMemory has no raw DDL, so its read case is the same declaration opened and
//! then re-registered on one instance.
//!
//! PostgreSQL cases run only when PERSISTENCEKIT_PG_URL names a scratch server.
//! Without it each test returns at once and passes, or fails when
//! POSTGRES_TEST_REQUIRED is "1" (`common::pg_base_url`).

mod support;
mod support_assertions;
mod support_registration;
mod support_rollback;

mod column_types;
#[cfg(feature = "test-support")]
mod forwarding;
mod inmemory;
mod pg;
mod rollback;
mod sqlite;
mod trait_default;
