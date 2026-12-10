//! A dataset table's declared columns.

use super::*;

/// The column names a dataset table holds, read from PRAGMA table_info: the
/// declared set a dataset projection is checked against. `None` when the table
/// does not exist (PRAGMA returns no rows), so a read of an absent dataset keeps
/// reporting the error SQLite gives for it rather than an undeclared column.
/// A failure preparing or stepping the PRAGMA is a `BackendError`, never read
/// as an absent table, so the read fails instead of continuing without a declaration check.
pub(super) fn dataset_declared_columns(
    conn: &Connection,
    table_name: &str,
) -> StorageResult<Option<std::collections::HashSet<String>>> {
    let mut stmt = conn
        .prepare_cached(&format!("PRAGMA table_info({})", quote_identifier(table_name)))
        .map_err(|e| StorageError::BackendError {
            underlying: format!("PRAGMA table_info: {e}"),
        })?;
    let names: std::collections::HashSet<String> = stmt
        .query_map([], |row| row.get::<_, String>(1))
        .map_err(|e| StorageError::BackendError {
            underlying: format!("PRAGMA table_info query: {e}"),
        })?
        .collect::<Result<_, _>>()
        .map_err(|e| StorageError::BackendError {
            underlying: format!("PRAGMA table_info query: {e}"),
        })?;
    Ok(if names.is_empty() { None } else { Some(names) })
}
