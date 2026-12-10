//! Rewrite the migrations ledger's legacy timestamps at open.

use super::*;

/// Normalize migration-ledger `applied_at` values during ordinary schema application.
/// INTEGER epoch milliseconds become TEXT, including zero becoming epoch TEXT.
/// An epoch TEXT sentinel takes this call's timestamp, so INTEGER zero needs a
/// subsequent schema application to reach that timestamp.
pub(super) fn normalize_legacy_migration_timestamps(conn: &rusqlite::Connection) -> StorageResult<()> {
    let timestamp = format_iso8601(chrono::Utc::now().timestamp_millis());
    normalize_migration_timestamps(conn, &timestamp, false)
}
