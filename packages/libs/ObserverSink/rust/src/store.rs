//! StatsStore — SQLite stats-store schema, open/migrate, and retention.
//!
//!   - Tables: metric_samples, event_samples, control, topology_snapshots.
//!   - All timestamps stored as TEXT (ISO-8601 UTC).
//!   - Retention methods take a caller-supplied cutoff — no clock reads inside.
//!   - Monitoring flag: "monitoring" row in `control` table, value "1"/"0".
//!
//! ## Lifecycle
//!
//! Each `StatsStore` instance moves `created` -> `opened` -> `closed`; `closed`
//! is terminal. `open()` is where the instance declares its schema (S-205 item 5),
//! so every public I/O method refuses unless the instance is `opened`, with the
//! typed refusal `StorageError::BackendUnavailable { reason: NOT_OPEN_REASON }`
//! (`StatsStore::is_not_open_refusal` identifies it). The state is the store's
//! own, not the backend's: an unopened instance on a file another instance
//! already opened is still refused.
//!
//! ## Thread safety
//!
//! `StatsStore` holds its `persistence_kit::SqliteStorage` in an `Arc`. The
//! `rusqlite` connection is serialised behind a `Mutex` inside `SqliteStorage`,
//! so concurrent calls on one `StatsStore` from multiple threads are safe. The
//! lifecycle state and the count of admitted calls sit behind the `Mutex` of an
//! `AdmissionGate`, so `StatsStore` stays `Send + Sync`. `close()` waits for the
//! calls already admitted to finish before it closes storage.

mod admission;
mod admission_gate;
mod decode_tags_json;
mod dropbox_metric_aggregate;
mod encode_tags_json;
mod epoch_to_iso8601;
mod event_row;
mod event_row_impl;
mod iso8601_to_epoch;
mod make_schema;
mod metric_row;
mod metric_row_impl;
mod monitoring_migration_arm;
mod retention_ceiling_second_floor;
mod stats_store_constants;
mod stats_store_control;
mod stats_store_latest_metrics;
mod stats_store_lifecycle;
mod stats_store_metric_aggregates;
mod stats_store_monitoring;
mod stats_store_monitoring_migration;
mod stats_store_new;
mod stats_store_queries;
mod stats_store_query_metrics_by_names;
mod stats_store_refusal;
mod stats_store_retention;
mod stats_store_schema;
mod stats_store_schema_impl;
mod stats_store_seed_control;
mod stats_store_storage_stats;
mod stats_store_topology_read;
mod stats_store_topology_write;
mod stats_store_writes;

pub use dropbox_metric_aggregate::DropboxMetricAggregate;
pub use event_row::EventRow;
pub use metric_row::MetricRow;
pub use stats_store_schema::StatsStoreSchema;

use std::sync::Arc;

use persistence_kit::SqliteStorage;

use admission_gate::AdmissionGate;

/// Manages the SQLite stats store.
///
/// Operations:
/// - Schema declaration + open/migrate.
/// - Monitoring flag read/write.
/// - `insert_metric` / `insert_event`.
/// - `query_metrics` / `query_events`.
/// - `delete_metrics_before` / `delete_events_before` (retention).
///
/// All methods take `&self` (the underlying storage is synchronised internally
/// by `SqliteStorage`'s `Mutex`-backed connection; the lifecycle state by the
/// `AdmissionGate`'s `Mutex`).
///
/// Lifecycle: `open()` must succeed before any read or write. Every public I/O
/// method returns the not-open refusal (see `NOT_OPEN_REASON`) on an instance
/// that was never opened or has been closed; a closed instance cannot be reopened.
/// A call admitted before `close()` runs to completion: `close()` waits for it.
pub struct StatsStore {
    storage: Arc<SqliteStorage>,
    /// Lifecycle state and the calls in flight. Enforced here rather than by the
    /// backend because `SqliteStorage::close` does not stop later row operations.
    gate: AdmissionGate,
    /// Test-only seam for the control-row seed race (SPEC §4.3).
    ///
    /// `seed_control_if_absent` calls this with the key being seeded, after its
    /// existence check and before its transaction. A test sets it to make another
    /// handle insert the same key inside that window; the transaction's re-check then
    /// meets a row it did not see at the existence check. Set through `set_seed_hook`.
    /// Compiled into test builds and the `test-seams` feature only; production never
    /// sets it.
    /// `Fn` (not `FnMut`) because the hook is shared, and `Send + Sync` so
    /// `StatsStore` stays `Send + Sync`.
    #[cfg(any(test, feature = "test-seams"))]
    seed_hook: Option<Box<dyn Fn(&str) + Send + Sync>>,
}
