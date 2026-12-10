// StorageError.swift

import Foundation

// CustomStringConvertible preserves existing cases' descriptions for
// String(describing:), interpolation and print. Without CustomDebugStringConvertible,
// String(reflecting:), debugPrint and dump use the description without the
// PersistenceKit.StorageError type qualifier.
public enum StorageError: Error, Sendable, Equatable, CustomStringConvertible {
    case backendUnavailable(reason: String)
    case schemaMismatch(expected: Int, actual: Int)
    case migrationFailed(version: Int, reason: String)
    case constraintViolation(detail: String)
    case poolExhausted(timeout: TimeInterval)
    case transactionConflict(detail: String)
    /// The open transaction ended underneath its block after a failed
    /// statement: SQLite rolled the whole transaction back by itself (a full
    /// disk or an I/O error), or a PostgreSQL statement failed and the server
    /// aborted the transaction. The block fails with this error; no operation
    /// the block makes after the error, and no COMMIT, reaches the database
    /// (PERSISTENCEKIT_SPEC B-2c).
    case transactionEnded(detail: String)
    case typeMismatch(column: String, expected: ColumnType, actual: String)
    case rowNotFound(table: String, key: String)
    case duplicateKey(table: String, key: String)
    case invalidQuery(detail: String)
    case appendOnlyViolation(table: String)
    case backendError(underlying: String)
    /// A stored value could not be parsed back to its declared type. The
    /// `storedText` field carries the raw string from SQLite for diagnosis.
    /// This is thrown instead of silently substituting a default (e.g. a random
    /// UUID or epoch-0 timestamp) so callers know their data is corrupt.
    case corruptStoredValue(table: String, column: String, storedText: String)
    /// The supplied `EstateConfiguration` contains a value that is invalid for
    /// the current platform or runtime. For example, selecting `.nlTagger` on
    /// a non-Apple platform (where `NaturalLanguage` is unavailable) produces
    /// this error at configuration validation time. A PostgreSQL connection
    /// string the parser refuses raises it at open, with the reason `invalid
    /// connection string: <reason>` and never the string, which carries the
    /// password (PERSISTENCEKIT_SPEC I-9a). Fail-closed: an invalid
    /// configuration is rejected before any storage is opened.
    case invalidConfiguration(reason: String)
    /// A storage surface is gated off until its prerequisites land.
    /// The `feature` string names the gate so the caller knows which
    /// capability is unavailable and why.
    ///
    /// The as-of query gate stays closed until lineage-wide expunge
    /// and the erasure overlay are both implemented, preventing
    /// the governance defect where an as-of read resurfaces un-erased payload
    /// from a superseded lineage version.
    case featureGated(feature: String)
    /// A caller-supplied SQL identifier (column name, table name) contains
    /// characters outside the safe set `[A-Za-z_][A-Za-z0-9_]*`. Allowing
    /// arbitrary identifiers into a dynamically-constructed SELECT list is a
    /// SQL-injection vector even when the name is double-quoted, because a
    /// name containing `"` can break out of the quoting and alter the query.
    case invalidIdentifier(name: String)
    /// A projected read (a non-empty column list) names a column that the
    /// table's schema declaration does not declare. The whole read is refused
    /// before the row SELECT is issued: no rows are returned, and a lenient
    /// read counts nothing as skipped. Malformed names are `invalidIdentifier`,
    /// and they are checked first. On a dataset route, identifiers are checked
    /// before schema discovery and the declaration is checked after it
    /// (PERSISTENCEKIT_SPEC I-3b, S-190).
    case undeclaredColumn(table: String, column: String)
    /// SQLite's recorded process initialisation failed. An open routed through
    /// `SQLiteOpen.sqliteOpenV2`, or the encrypted-estate mint scan, throws this
    /// before opening a handle; every later routed open in the process is
    /// refused until the process restarts (R-272).
    case sqliteInitializeFailed(rc: Int32)

    /// Preserves the synthesized descriptions of existing cases. The SQLite
    /// initialisation refusal uses EstateEncryption's byte-pinned text (R-272),
    /// and the undeclared-column refusal uses its own hand-written text, which
    /// both ports render identically (S-190).
    public var description: String {
        // Reflection on each payload preserves the stdlib's quoting, escaping,
        // numeric formatting and module-qualified ColumnType representation.
        switch self {
        case let .backendUnavailable(reason):
            return "backendUnavailable(reason: \(String(reflecting: reason)))"
        case let .schemaMismatch(expected, actual):
            return "schemaMismatch(expected: \(String(reflecting: expected)), actual: \(String(reflecting: actual)))"
        case let .migrationFailed(version, reason):
            return "migrationFailed(version: \(String(reflecting: version)), reason: \(String(reflecting: reason)))"
        case let .constraintViolation(detail):
            return "constraintViolation(detail: \(String(reflecting: detail)))"
        case let .poolExhausted(timeout):
            return "poolExhausted(timeout: \(String(reflecting: timeout)))"
        case let .transactionConflict(detail):
            return "transactionConflict(detail: \(String(reflecting: detail)))"
        case let .transactionEnded(detail):
            return "transactionEnded(detail: \(String(reflecting: detail)))"
        case let .typeMismatch(column, expected, actual):
            return "typeMismatch(column: \(String(reflecting: column)), expected: \(String(reflecting: expected)), actual: \(String(reflecting: actual)))"
        case let .rowNotFound(table, key):
            return "rowNotFound(table: \(String(reflecting: table)), key: \(String(reflecting: key)))"
        case let .duplicateKey(table, key):
            return "duplicateKey(table: \(String(reflecting: table)), key: \(String(reflecting: key)))"
        case let .invalidQuery(detail):
            return "invalidQuery(detail: \(String(reflecting: detail)))"
        case let .appendOnlyViolation(table):
            return "appendOnlyViolation(table: \(String(reflecting: table)))"
        case let .backendError(underlying):
            return "backendError(underlying: \(String(reflecting: underlying)))"
        case let .corruptStoredValue(table, column, storedText):
            return "corruptStoredValue(table: \(String(reflecting: table)), column: \(String(reflecting: column)), storedText: \(String(reflecting: storedText)))"
        case let .invalidConfiguration(reason):
            return "invalidConfiguration(reason: \(String(reflecting: reason)))"
        case let .featureGated(feature):
            return "featureGated(feature: \(String(reflecting: feature)))"
        case let .invalidIdentifier(name):
            return "invalidIdentifier(name: \(String(reflecting: name)))"
        case let .undeclaredColumn(table, column):
            return "projected read refused: table \(table) does not declare column \(column)"
        case let .sqliteInitializeFailed(rc):
            return "SQLite failed to initialise in this process (rc=\(rc)); every open routed through sqliteOpenV2 is refused until the process restarts, and nothing was opened"
        }
    }
}
