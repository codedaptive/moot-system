//! StorageError's Display text and its `std::error::Error` conformance.

use super::StorageError;

impl std::fmt::Display for StorageError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            StorageError::BackendUnavailable { reason } => {
                write!(f, "backend unavailable: {}", reason)
            }
            StorageError::SchemaMismatch { expected, actual } => write!(
                f,
                "schema mismatch: expected v{}, got v{}",
                expected, actual
            ),
            StorageError::MigrationFailed { version, reason } => {
                write!(f, "migration to v{} failed: {}", version, reason)
            }
            StorageError::ConstraintViolation { detail } => {
                write!(f, "constraint violation: {}", detail)
            }
            StorageError::PoolExhausted { timeout_secs } => {
                write!(f, "connection pool exhausted after {}s", timeout_secs)
            }
            StorageError::TransactionConflict { detail } => {
                write!(f, "transaction conflict: {}", detail)
            }
            StorageError::TransactionEnded { detail } => {
                write!(f, "transaction ended: {}", detail)
            }
            StorageError::TypeMismatch {
                column,
                expected,
                actual,
            } => write!(
                f,
                "type mismatch on column {}: expected {:?}, got {}",
                column, expected, actual
            ),
            StorageError::RowNotFound { table, key } => {
                write!(f, "row not found: {}.{}", table, key)
            }
            StorageError::DuplicateKey { table, key } => {
                write!(f, "duplicate key in {}: {}", table, key)
            }
            StorageError::InvalidQuery { detail } => write!(f, "invalid query: {}", detail),
            StorageError::AppendOnlyViolation { table } => {
                write!(f, "table {} is append-only", table)
            }
            StorageError::BackendError { underlying } => write!(f, "backend error: {}", underlying),
            StorageError::CorruptStoredValue { table, column, stored_text } => write!(
                f,
                "corrupt stored value in {}.{}: cannot parse {:?}",
                table, column, stored_text
            ),
            StorageError::InvalidConfiguration { reason } => {
                write!(f, "invalid estate configuration: {}", reason)
            }
            StorageError::FeatureGated { feature } => {
                write!(f, "feature gated: {} is not yet enabled", feature)
            }
            StorageError::InvalidIdentifier { name } => {
                write!(f, "invalid SQL identifier: {:?} — only [A-Za-z_][A-Za-z0-9_]* is allowed", name)
            }
            StorageError::UndeclaredColumn { table, column } => write!(
                f,
                "projected read refused: table {} does not declare column {}",
                table, column
            ),
            StorageError::SqliteInitializeFailed { rc } => write!(
                f,
                "SQLite failed to initialise in this process (rc={rc}); every open routed through \
                 sqliteOpenV2 is refused until the process restarts, and nothing was opened"
            ),
        }
    }
}

impl std::error::Error for StorageError {}
