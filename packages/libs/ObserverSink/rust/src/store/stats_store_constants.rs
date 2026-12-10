//! `StatsStore`'s public constants: schema version, named-query row cap, not-open reason.

use super::StatsStore;

impl StatsStore {
    /// Current schema version for ObserverSink. The last declared migration in
    /// `make_schema()` must end at this value (see `ladder_end_tests`): populated
    /// stores exist, so any bump needs a migration step.
    pub const SCHEMA_VERSION: i32 = 6;

    /// Hard cap on the row count of any bounded `query_metrics_by_names` call.
    ///
    /// A supplied `limit` larger than this is clamped, so no single named-set
    /// query can materialize more than this many rows even if a caller passes
    /// an oversized (or attacker-influenced) limit. Justified by legitimate
    /// production rates: the perf-health duty writes 11 metric rows per estate
    /// per 24 h cadence and default retention is 7 days (steady state ≈ 77
    /// rows/estate); 8192 covers >100 estates at default retention, or ~2
    /// estate-years of daily samples with retention disabled.
    ///
    /// The `None`-limit path is not capped: it stays unbounded and ascending, for
    /// full-history consumers.
    pub const MAX_METRIC_ROWS_PER_NAMED_QUERY: usize = 8192;

    /// Reason carried by the not-open refusal,
    /// `StorageError::BackendUnavailable { reason: NOT_OPEN_REASON.to_string() }`.
    ///
    /// Every public I/O method returns that refusal on an instance that is not
    /// opened (never opened, or closed), and `open()` returns it on a closed
    /// instance. The text is byte-identical to the Swift port's
    /// `StatsStore.notOpenReason`; identify the refusal with `is_not_open_refusal`,
    /// not by matching the text at the call site.
    pub const NOT_OPEN_REASON: &'static str =
        "StatsStore is not open: call open() before any read or write; a closed store cannot be reopened";
}
