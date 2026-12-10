// PostgreSQLSkipLog.swift
//
// The OSLog line for a row the PostgreSQL lenient scan skips. Kept in its own
// file because the rest of this module imports swift-log's `Logging` for
// PostgresNIO, and importing OSLog beside it makes `Logger` ambiguous.

import MootProductIdentity
import OSLog

private let postgresRowStoreLog = Logger(
    subsystem: MootProductIdentity.Logging.subsystem,
    category: "PersistenceKitPostgreSQL.RowStore")

/// Log one row `PostgreSQLRowStore.querySkipCorrupt` skipped. `detail` is the
/// `corruptStoredValue` text, which names the decode failure and never the
/// stored value (`decodeCell` withholds it), so it is logged public, as the
/// SQLite backend logs its skip. The one exception is a timestamp outside
/// 0001-9999, whose text names the stored instant
/// (`PostgresTimestampCell.outOfRangeText`, PERSISTENCEKIT_SPEC I-3a): an
/// out-of-range timestamp, not row content.
func logPostgresSkippedRow(table: String, column: String, detail: String) {
    postgresRowStoreLog.warning(
        "[querySkipCorrupt] Skipping a row in table '\(table, privacy: .public)' (column='\(column, privacy: .public)': \(detail, privacy: .public)). Row skipped until repaired."
    )
}
