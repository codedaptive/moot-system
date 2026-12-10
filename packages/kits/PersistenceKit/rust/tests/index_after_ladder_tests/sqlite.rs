//! SQLite: declared indices are created after the hop that adds their column, and on reopen.

use super::*;

// ── SQLite ──────────────────────────────────────────────────────────────────

/// The index must be created after the hop that adds its column. The probe
/// reads the index's presence at hop time: 0 proves the index was not yet
/// created when the ladder ran. The index and the column must both exist once
/// the open returns.
#[test]
fn sqlite_declared_index_is_created_after_the_hop_that_adds_its_column() {
    let dir = ScratchDir::new("pk_index_after_ladder");
    let path = dir.file("estate.db");
    {
        let storage = open_sqlite(&path, &v1());
        storage.row_store().insert(TABLE, row("c1", "p")).expect("insert under v1");
        storage.close().expect("close v1");
    }
    open_sqlite(&path, &v2_probed()).close().expect("close v2");

    let conn = read_only(&path);
    let probed: i64 = conn
        .query_row(&format!(r#"SELECT "n" FROM "{PROBE_TABLE}""#), [], |r| r.get(0))
        .expect("the 1->2 hop wrote the probe table");
    assert_eq!(
        probed, 0,
        "{INDEX} existed while the 1->2 hop ran: declared indices must be created after the ladder"
    );
    let ddl = sqlite_index_sql(&conn).expect("the declared index exists after open v2");
    assert!(ddl.contains("operational_bitmap"), "index DDL does not name the added column: {ddl}");
    assert!(sqlite_has_column(&conn, "operational_bitmap"), "the 1->2 hop did not add operational_bitmap");
}

/// An index declared on an estate already at the version is created by the
/// reopen that first declares it. The reopen runs no hop, so this guards the
/// path where the open has nothing to migrate: index creation must still run.
#[test]
fn sqlite_index_added_to_a_current_estate_is_created_on_reopen() {
    let dir = ScratchDir::new("pk_index_after_ladder");
    let path = dir.file("estate.db");
    open_sqlite(&path, &v1()).close().expect("close v1");
    // The hop runs here, with no index declared.
    open_sqlite(&path, &v2(false)).close().expect("close v2 without the index");
    // Reopen at the current version with the index declared.
    open_sqlite(&path, &v2(true)).close().expect("close reopened v2");

    let conn = read_only(&path);
    let ddl = sqlite_index_sql(&conn).expect("the index declared on reopen exists after that open");
    assert!(ddl.contains("operational_bitmap"), "index DDL does not name the added column: {ddl}");
}

/// A fresh estate opened directly at v2 gets the column and the index.
#[test]
fn sqlite_fresh_estate_opened_at_v2_has_the_column_and_the_index() {
    let dir = ScratchDir::new("pk_index_after_ladder");
    let path = dir.file("estate.db");
    open_sqlite(&path, &v2(true)).close().expect("close fresh v2");

    let conn = read_only(&path);
    assert!(sqlite_has_column(&conn, "operational_bitmap"), "fresh v2 estate lacks operational_bitmap");
    let ddl = sqlite_index_sql(&conn).expect("fresh v2 estate has the declared index");
    assert!(ddl.contains("operational_bitmap"), "index DDL does not name the column: {ddl}");
}
