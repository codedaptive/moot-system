// conformance_unit.rs
//
// The conformance case that opens no store: section 1, the schema-version pin. The
// SQLite-backed sections are in tests/integration/conformance.rs.

use observer_sink::StatsStore;

#[test]
fn schema_version() {
    // Pinned: bumping SCHEMA_VERSION must be a deliberate, migrated change.
    assert_eq!(StatsStore::SCHEMA_VERSION, 6);
}
