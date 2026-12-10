//! Storage parity on PostgreSQL, live (PERSISTENCEKIT_SPEC I-3 and the
//! error table).
//!
//! - Every instant of the shared fixture `Tests/Conformance/timestamp_text_edges.tsv`
//!   reads back to its millisecond, and the server's own text for it (in its
//!   proleptic Gregorian calendar) is the fixture text. An instant past year
//!   9999 is stored clamped, as SQLite writes it.
//! - A duplicate insert is `DuplicateKey`; an update of an append-only table
//!   is `AppendOnlyViolation` (both keyed on SQLSTATE).
//! - A fingerprint, an array and a JSON value read back as they were bound
//!   (SPEC B-21); a JSONB value reads as its text and a NULL one as `Null`; a value that does
//!   not decode raises `CorruptStoredValue` and never reads as `Null` (I-3a).
//! - A physical column the declaration does not carry stays out of a read.
//! - The ladder (I-7): a hole is refused with nothing changed; a failed hop
//!   rolls back whole and the hops before it stay committed.
//!   pooled and in a block, and in a block it ends the block (B-2c).
//!
//! Runs only when PERSISTENCEKIT_PG_URL names a scratch server; without it
//! each case records a skip and passes, or fails when POSTGRES_TEST_REQUIRED
//! is "1" (`common::pg_base_url`).

mod support;

mod ladder_and_counts;
mod mid_stream;
mod reads;
mod writes_and_errors;
