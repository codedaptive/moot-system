//! observer-sink
//!
//! Reusable PersistenceKit-backed `StatsSink`, stats-store schema, and retention
//! for the MOOTx01 manager pipeline.
//!
//! ## Architecture
//!
//! Consumers install a `PersistenceStatsSink` in the `Intellectus` global holder.
//! Each `receive` call checks the store-level monitoring flag row; if the flag
//! is `"1"`, the sample is serialised into the appropriate table in the `StatsStore`.
//!
//! ## Schema
//!
//! Four tables, at schema version `StatsStore::SCHEMA_VERSION`:
//! - `metric_samples`:       metric observations (name, value, tags-JSON, ts TEXT, dropbox_id)
//! - `event_samples`:        topology events (kind, noun_type, estate_row_id, estate, ts TEXT, dropbox_id)
//! - `control`:              global monitoring flag + retention metadata (key-value TEXT pairs)
//! - `topology_snapshots`:   one row per estate, latest-wins upsert (estate PK, generated_at TEXT,
//!                          payload TEXT, topology_fingerprint TEXT NULL)
//!
//! All timestamps are TEXT (ISO-8601 UTC). The `ts: f64` (epoch seconds) from
//! `StatSample` is converted at the store boundary. No REAL timestamp columns exist.
//!
//! ## Behaviour
//!
//! - The monitoring flag is the `"monitoring"` row: `"1"` = on, `"0"` = off.
//! - Retention takes the cutoff as a parameter; no clock is read inside the engine.
//! - `PersistenceStatsSink::receive` is synchronous and checks the flag before each insert.

mod store;
mod sink;

pub use store::{StatsStore, StatsStoreSchema, MetricRow, EventRow, DropboxMetricAggregate};
pub use sink::PersistenceStatsSink;
// Re-export StorageStats so callers of storage_stats() can name the return type
// without a direct persistence_kit dependency in their own crate.
pub use persistence_kit::StorageStats;
