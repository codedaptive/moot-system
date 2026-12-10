//! The `main` catalog lookup behind `table_exists`, `audit_table_exists` and
//! the schema ledger probe.

use crate::error::StorageResult;
use rusqlite::{Connection, OptionalExtension};

/// Whether `main` holds a base table named `name`. The lookup is
/// `main.sqlite_master` with `type = 'table'` and the name bound as a
/// parameter and compared `COLLATE NOCASE`, so a view or index of that name is
/// not the table and an attached shard or temp table is not seen. A failed
/// catalog statement is the error `map_sql_err` gives it, never `false`.
pub(super) fn main_base_table_exists(conn: &Connection, name: &str) -> StorageResult<bool> {
    conn.query_row(
        "SELECT 1 FROM main.sqlite_master \
         WHERE type = 'table' AND name = ?1 COLLATE NOCASE LIMIT 1",
        [name],
        |_| Ok(()),
    )
    .optional()
    .map(|row| row.is_some())
    .map_err(|e| super::map_sql_err(e, name))
}
