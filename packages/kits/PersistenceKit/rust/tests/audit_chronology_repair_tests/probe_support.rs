//! Index and row probes: index entries, literal entries, mismatches, query plans, integrity, stored tuples.

use rusqlite::types::Value;
use rusqlite::{params, Connection};
use uuid::Uuid;

/// The entries of `index` as its covering projection reads them: rowid and the three components as the
/// index stores them. A literal entry shows up here as text.
pub(super) fn index_entries(conn: &Connection, index: &str) -> Vec<(i64, Value, Value, Value)> {
    let sql = format!(r#"SELECT rowid, "physical_time", "logical_count", "node_id" FROM "_storagekit_audit" INDEXED BY "{index}""#);
    let mut stmt = conn.prepare(&sql).expect("prepare the index projection");
    let rows = stmt
        .query_map([], |r| {
            Ok((
                r.get::<_, i64>(0)?,
                r.get::<_, Value>(1)?,
                r.get::<_, Value>(2)?,
                r.get::<_, Value>(3)?,
            ))
        })
        .expect("query the index projection");
    rows.map(|row| row.expect("index row")).collect()
}

/// The entries whose physical component is text: the signature of an index built while its component
/// name resolved as a DQS string literal.
pub(super) fn literal_entries(conn: &Connection, index: &str) -> usize {
    index_entries(conn, index).iter().filter(|entry| matches!(entry.1, Value::Text(_))).count()
}

/// Rows on which `index` and the table disagree over `columns`, counted in both directions with EXCEPT.
/// Zero means the index holds exactly the entries the table implies. EXCEPT treats NULLs as equal, so a
/// NULL component that the index also holds as NULL is not a mismatch.
pub(super) fn mismatches(conn: &Connection, index: &str, columns: &str) -> i64 {
    let covering = format!(r#"SELECT {columns} FROM "_storagekit_audit" INDEXED BY "{index}""#);
    let table = format!(r#"SELECT {columns} FROM "_storagekit_audit" NOT INDEXED"#);
    let sql = format!(
        "SELECT (SELECT COUNT(*) FROM ({covering} EXCEPT {table})) + (SELECT COUNT(*) FROM ({table} EXCEPT {covering}))"
    );
    conn.query_row(&sql, [], |r| r.get(0)).expect("count the mismatches")
}

/// The EXPLAIN QUERY PLAN detail lines for `sql`.
fn plan(conn: &Connection, sql: &str) -> Vec<String> {
    let mut stmt = conn.prepare(&format!("EXPLAIN QUERY PLAN {sql}")).expect("prepare the plan");
    stmt.query_map([], |r| r.get::<_, String>(3))
        .expect("query the plan")
        .map(|line| line.expect("plan line"))
        .collect()
}

/// True when `index`, read over `columns`, is a covering scan. The detector compares entries only through
/// a covering projection, so this is its precondition.
pub(super) fn covering(conn: &Connection, index: &str, columns: &str) -> bool {
    let sql = format!(r#"SELECT {columns} FROM "_storagekit_audit" INDEXED BY "{index}""#);
    plan(conn, &sql).iter().any(|line| line.contains(&format!("USING COVERING INDEX {index}")))
}

pub(super) fn integrity(conn: &Connection) -> String {
    conn.query_row("PRAGMA integrity_check", [], |r| r.get(0)).expect("integrity_check")
}

/// A row's stored packed hlc and components, read with `NOT INDEXED` so that no index answers.
pub(super) fn stored(conn: &Connection, event: Uuid) -> (Option<i64>, Option<i64>, Option<i64>, Option<i64>) {
    conn.query_row(
        r#"SELECT "hlc", "physical_time", "logical_count", "node_id" FROM "_storagekit_audit" NOT INDEXED WHERE "event_id" = ?1"#,
        params![event.to_string()],
        |r| {
            Ok((
                r.get::<_, Option<i64>>(0)?,
                r.get::<_, Option<i64>>(1)?,
                r.get::<_, Option<i64>>(2)?,
                r.get::<_, Option<i64>>(3)?,
            ))
        },
    )
    .expect("the stored row")
}

/// A row's stored packed hlc in its SQLite storage class, with its three components, read from `table` with
/// `NOT INDEXED`. The packed hlc is read as a `Value` because a refused row holds TEXT, REAL or BLOB there.
/// The view test reads through its renamed base table, since the view shadows `_storagekit_audit`.
pub(super) fn stored_in(conn: &Connection, table: &str, event: Uuid) -> (Value, Option<i64>, Option<i64>, Option<i64>) {
    conn.query_row(
        &format!(r#"SELECT "hlc", "physical_time", "logical_count", "node_id" FROM "{table}" NOT INDEXED WHERE "event_id" = ?1"#),
        params![event.to_string()],
        |r| {
            Ok((
                r.get::<_, Value>(0)?,
                r.get::<_, Option<i64>>(1)?,
                r.get::<_, Option<i64>>(2)?,
                r.get::<_, Option<i64>>(3)?,
            ))
        },
    )
    .expect("the stored row")
}
