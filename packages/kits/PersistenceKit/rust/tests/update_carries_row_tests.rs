//! Update carries the statement's row (S-245, K-481, ruling S-298), through the
//! public storage surface. Swift twins: `SQLiteUpdateCarriesRowTests` and
//! `PostgreSQLUpdateCarriesRowTests`; names pair by R-14.
//!
//! SQLite: an update's `values` is the post-update row the statement returns,
//! decoded as the read path decodes it, or `None` when the pairing is not
//! certain. Its key follows the B-11 delete rule, so a TEXT primary key emits.
//! PostgreSQL: `values` is the declared columns plus the key column, on the
//! pooled row store and on the transaction row store; `changed_columns` stays
//! `None`.
//!
//! Every expected row is read back with `query` on an estate with the read cache
//! off, so "the row as the backend reads it" comes from the database. The
//! PostgreSQL tests decide through `common::pg_base_url`: they fail without a
//! server when POSTGRES_TEST_REQUIRED is "1". No sleeps: a change that must
//! arrive is waited for with a bounded `recv_timeout`, and a change that must not
//! arrive is checked only after its write has returned.

mod support;
mod support_tables;
mod support_checks;
mod support_checks_keys;
mod support_checks_generated;
mod sqlite;
mod sqlite_keyless;
mod postgres;
