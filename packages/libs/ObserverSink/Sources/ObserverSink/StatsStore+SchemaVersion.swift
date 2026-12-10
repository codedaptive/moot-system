// StatsStore+SchemaVersion.swift
//
// StatsStore.schemaVersion: the stats store's current schema version.

extension StatsStore {
    /// The current schema version for ObserverSink. Bumping it requires a
    /// Migration entry in `schema`; the migration ladder documents what each
    /// version adds.
    public static let schemaVersion = 6
}
