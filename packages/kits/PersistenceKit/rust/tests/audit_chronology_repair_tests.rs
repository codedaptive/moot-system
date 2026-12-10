//! The chronological audit repair (`SqliteStorage::repair_audit_chronology`, S-72): an explicit upgrade
//! that fixes what an ordinary open does not. It rebuilds a chronological index whose entries were
//! written as string literals, and it restores the HLC component columns of rows that a partial backfill
//! left at zero or at NULL. It also adds missing HLC and reason columns (S-119, S-151, S-271),
//! drops the packed-column indexes and normalizes legacy ledger timestamps, all in one transaction. The
//! invariant columns `event_id`, `hlc` and `row_id` are required and are never added.
//!
//! Historical estates are copied from shared, checked-in bytes generated with double-quoted strings
//! (DQS) on. An index created before its columns exist holds their names as string literals; a later
//! ADD COLUMN does not rewrite those entries. Tests reopen only their private copies through routed
//! DQS-off connections. The historical fixtures skip ordinary `open()`, which can change their shape;
//! healthy fixtures use the ordinary open and append paths. Repair runs on a storage constructed with
//! `SqliteStorage::new`, without an ordinary schema open on that handle. Every chronological proof reads
//! through the shipped `audit_log()` or a covering index projection.
//!
//! Two seams are read only with the `test-support` feature:
//! `SqliteStorage::repair_connection_total_changes()` returns the repair connection's `total_changes()`,
//! and `SqliteStorage::repair_connection_accepts_double_quoted_strings()` reports whether that connection
//! resolves an unknown double-quoted name to its own text. Without the feature, only these probes and
//! the probe-only DQS test are omitted; all feature-independent repair assertions still run.

mod support;
mod row_support;
mod probe_support;
mod observer_support;
mod estate_support;
mod index_rebuild;
mod refusal_support;
mod refusals;
mod rollback_and_plan;
mod legacy_support;
mod legacy_estate_support;
mod legacy_columns;
mod epoch_support;
mod legacy_timestamps_and_rollback;
mod reserve12_support;
mod reserve12_probe_support;
mod reserve12;
