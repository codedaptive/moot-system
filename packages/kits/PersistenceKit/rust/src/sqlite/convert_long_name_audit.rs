//! Converts an audit table written with the long column names to the short
//! on-disk names the current code reads.
//!
//! Earlier Rust builds wrote `_storagekit_audit` with the in-memory field names
//! (`before_adjective`, `after_lattice_anchor`, ...). Reads and appends name
//! only the short columns, so such a table must be converted before use.
//! Renaming the columns in place keeps every row, the primary key and the
//! indices; rebuilding the table would copy every row for the same result.

use crate::error::{StorageError, StorageResult};
use rusqlite::{Connection, OptionalExtension};

const AUDIT: &str = "_storagekit_audit";

/// Long name to short name, for the columns every long-name layout has.
const RENAMES: [(&str, &str); 8] = [
    ("before_adjective", "before_adj"),
    ("before_operational", "before_op"),
    ("before_provenance", "before_pv"),
    ("after_adjective", "after_adj"),
    ("after_operational", "after_op"),
    ("after_provenance", "after_pv"),
    ("before_lattice_anchor", "before_udc"),
    ("after_lattice_anchor", "after_udc"),
];

/// The `*_lattice_qid` columns came later, so a long-name table may lack them:
/// each is renamed when present and added with its current type otherwise.
const QID_COLUMNS: [(&str, &str, &str); 2] = [
    ("before_lattice_qid", "before_qid", "INTEGER"),
    ("after_lattice_qid", "after_qid", "INTEGER NOT NULL DEFAULT 0"),
];

/// Renames a long-name `_storagekit_audit` base table's columns to the short
/// names. No base table of that name (a view is not one), or no
/// `before_adjective` column, leaves the database untouched. The caller runs
/// this inside one transaction level, so any failure rolls every step back and
/// returns the error.
pub(super) fn convert_long_name_audit(conn: &Connection) -> StorageResult<()> {
    if !super::main_base_table_exists(conn, AUDIT)?
        || !audit_column_exists(conn, "before_adjective")?
    {
        return Ok(());
    }
    let exec = |sql: String| {
        conn.execute_batch(&sql)
            .map_err(|e| StorageError::BackendError {
                underlying: format!("ddl: {e}"),
            })
    };
    for (long, short) in RENAMES {
        exec(format!(
            r#"ALTER TABLE "{AUDIT}" RENAME COLUMN "{long}" TO "{short}""#
        ))?;
    }
    for (long, short, column_type) in QID_COLUMNS {
        if audit_column_exists(conn, long)? {
            exec(format!(
                r#"ALTER TABLE "{AUDIT}" RENAME COLUMN "{long}" TO "{short}""#
            ))?;
        } else {
            exec(format!(
                r#"ALTER TABLE "{AUDIT}" ADD COLUMN "{short}" {column_type}"#
            ))?;
        }
    }
    Ok(())
}

/// Whether `_storagekit_audit` has a column named `column`. A failed probe is
/// an error, never "absent": reading it as absent would skip a conversion or
/// add a column on a table that could not be read.
pub(super) fn audit_column_exists(conn: &Connection, column: &str) -> StorageResult<bool> {
    conn.query_row(
        "SELECT 1 FROM pragma_table_info(?1) WHERE name = ?2",
        [AUDIT, column],
        |_| Ok(()),
    )
    .optional()
    .map(|row| row.is_some())
    .map_err(|e| super::map_sql_err(e, AUDIT))
}
