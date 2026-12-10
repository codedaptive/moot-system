// MonitoringMigrationArm.swift
//
// MonitoringMigrationArm: which write StatsStore.open()'s one-time monitoring
// migration makes, chosen from the two control rows it reads.

/// The write `StatsStore.open()` makes on an existing estate, for estates
/// seeded before monitoring defaulted to ON. Each arm leaves a
/// `monitoring_source` row in place, so no arm is selected again on re-open.
enum MonitoringMigrationArm: Sendable, Equatable {
    /// Monitoring "0" from the old default ("default" source): set monitoring
    /// to "1". The source stays "default".
    case flipOn
    /// Monitoring "0" with no source row: an operator opt-out cannot be told
    /// apart from the old default, so monitoring stays "0" and the source is
    /// set to "unknown".
    case markUnknown
    /// Monitoring not "0" (or absent) with no source row: the source is set
    /// to "default".
    case markDefault

    /// The arm for the current `monitoring` and `monitoring_source` values
    /// (`nil` for an absent row). Returns `nil` when no write is due: a "user"
    /// or "unknown" source, or "default" with monitoring other than "0".
    static func select(monitoring: String?, source: String?) -> MonitoringMigrationArm? {
        switch (monitoring, source) {
        case ("0", "default"): .flipOn
        case ("0", nil): .markUnknown
        case (_, nil): .markDefault
        default: nil
        }
    }
}
