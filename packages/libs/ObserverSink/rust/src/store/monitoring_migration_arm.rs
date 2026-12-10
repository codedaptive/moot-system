//! `MonitoringMigrationArm`: which write `open()`'s monitoring-source migration makes
//! on an existing estate, chosen from the two control rows it read.

/// The write the migration makes, chosen by `select`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum MonitoringMigrationArm {
    /// Monitoring "0" with source "default": a system seed no operator has changed.
    /// Monitoring becomes "1"; the source stays "default".
    FlipOn,
    /// Monitoring "0" with no source row: an operator opt-out cannot be told apart
    /// from a default-off seed. Monitoring stays "0"; the source becomes "unknown",
    /// so this arm does not run again.
    MarkUnknown,
    /// No source row and monitoring not "0": the source becomes "default".
    MarkDefault,
}

impl MonitoringMigrationArm {
    /// The arm for the `monitoring` and `monitoring_source` values (`None` for an
    /// absent row). Returns `None` when the estate is settled: a source of "user" or
    /// "unknown", or monitoring not "0" with any source row.
    pub(super) fn select(monitoring: Option<&str>, source: Option<&str>) -> Option<Self> {
        match (monitoring, source) {
            (Some("0"), Some("default")) => Some(Self::FlipOn),
            (Some("0"), None) => Some(Self::MarkUnknown),
            (_, None) => Some(Self::MarkDefault),
            _ => None,
        }
    }
}

#[cfg(test)]
#[path = "monitoring_migration_arm_tests.rs"]
mod tests;
