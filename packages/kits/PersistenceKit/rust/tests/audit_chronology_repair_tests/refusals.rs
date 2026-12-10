//! Refusals before any write: NULL and non-INTEGER packed hlcs, a view or missing audit table, a missing column.

use persistence_kit::StorageError;
use rusqlite::types::Value;
use rusqlite::params;
use crate::historical_fixtures;

use super::observer_support::Observer;
use super::probe_support::{literal_entries, stored, stored_in};
use super::refusal_support::{assert_non_integer_packed_refused, refused_packed_estate};
use super::row_support::{Stored, at, insert_legacy, insert_stored, packed};
use super::support::{
    INDEXES, LEGACY_TABLE, REPAIR_NOW_MS, TempDb, add_components, copy_historical_fixture, raw,
    storage_at,
};

#[test]
fn null_packed_source_refused_before_any_write() {
    // A NULL packed hlc is refused even when its components are complete. The refusal comes before any
    // write: the repair connection's total_changes does not move, the eligible sentinel row keeps its zero
    // components, the literal entries are still in the index so no DDL ran, the row count is unchanged, and
    // the observer sees no commit.
    let db = TempDb::new("null_hlc");
    let conn = copy_historical_fixture(&db.0, "SENTINEL_RUST");
    let sentinel_event = historical_fixtures::event_id(historical_fixtures::variant_number("SENTINEL_RUST"), 1);
    insert_stored(&conn, Stored { hlc: None, physical: Some(5), logical: Some(1), node: Some(1) });
    drop(conn);

    let storage = storage_at(&db.0);
    let observer = Observer::open(&db.0);
    let (data, schema) = (observer.data_version(), observer.schema_version());
    #[cfg(feature = "test-support")]
    let changes = storage.repair_connection_total_changes();
    let err = storage.repair_audit_chronology(REPAIR_NOW_MS).expect_err("a NULL packed hlc is refused");
    assert!(matches!(&err, StorageError::CorruptStoredValue { table, column, stored_text }
        if table == "_storagekit_audit" && column == "hlc" && stored_text == "NULL"),
        "exact NULL-packed refusal: {err:?}");
    #[cfg(feature = "test-support")]
    assert_eq!(storage.repair_connection_total_changes(), changes, "the repair connection changes no row");

    let conn = raw(&db.0);
    assert_eq!(
        stored(&conn, sentinel_event),
        (Some(packed(at(1_000_000_000, 0, 1))), Some(0), Some(0), Some(0)),
        "the eligible row is not written"
    );
    for (index, _) in INDEXES {
        assert_eq!(literal_entries(&conn, index), 1, "{index} keeps its stale entry: no DDL ran");
    }
    assert_eq!(observer.audit_rows(), 2, "no row is added or removed");
    assert_eq!((observer.data_version(), observer.schema_version()), (data, schema), "no commit");
}

#[test]
fn text_packed_hlc_refused_before_any_write() {
    // A TEXT packed hlc coerces to zero tuples, so without the refusal the repair stays eligible and writes
    // again on every run. quote() prints the text in single quotes.
    assert_non_integer_packed_refused("text_hlc", Value::Text("abc".into()), "'abc'");
}

#[test]
fn invalid_utf8_text_packed_hlc_refused_before_any_write() {
    let db = TempDb::new("invalid_utf8_text_hlc");
    let (sentinel, refused) = refused_packed_estate(&db.0, &[Value::Blob(vec![0xFF])]);
    {
        let conn = raw(&db.0);
        // SQLite permits invalid UTF-8 in TEXT, which cannot be represented by Value::Text's String.
        conn.execute(
            r#"UPDATE "_storagekit_audit" SET "hlc" = CAST(X'FF' AS TEXT) WHERE "event_id" = ?1"#,
            params![refused[0].to_string()],
        ).expect("store malformed UTF-8 as TEXT");
    }
    let storage = storage_at(&db.0);
    let observer = Observer::open(&db.0);
    let (data, schema) = (observer.data_version(), observer.schema_version());
    #[cfg(feature = "test-support")]
    let changes = storage.repair_connection_total_changes();
    let err = storage.repair_audit_chronology(REPAIR_NOW_MS).expect_err("a non-INTEGER packed hlc is refused");
    assert!(matches!(&err, StorageError::CorruptStoredValue { table, column, stored_text }
        if table == "_storagekit_audit" && column == "hlc" && stored_text == "'\u{FFFD}'"),
        "the quoted diagnostic uses lossy UTF-8 decoding: {err:?}");
    #[cfg(feature = "test-support")]
    assert_eq!(storage.repair_connection_total_changes(), changes, "the repair connection changes no row");

    let conn = raw(&db.0);
    // Read the malformed TEXT as bytes so checking preservation does not itself require valid UTF-8.
    let damaged: (Vec<u8>, String, i64, i64, i64) = conn.query_row(
        r#"SELECT CAST("hlc" AS BLOB), typeof("hlc"), "physical_time", "logical_count", "node_id"
           FROM "_storagekit_audit" NOT INDEXED WHERE "event_id" = ?1"#,
        params![refused[0].to_string()],
        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?, row.get(4)?)),
    ).expect("read the malformed TEXT without decoding it");
    assert_eq!(damaged, (vec![0xFF], "text".into(), 5, 1, 1), "the refused row is unchanged");
    assert_eq!(
        stored_in(&conn, "_storagekit_audit", sentinel),
        (Value::Integer(packed(at(1_000_000_000, 0, 1))), Some(0), Some(0), Some(0)),
        "the eligible row is not written"
    );
    for (index, _) in INDEXES {
        assert_eq!(literal_entries(&conn, index), 1, "{index} keeps its stale entry: no DDL ran");
    }
    assert_eq!(observer.audit_rows(), 2, "no row is added or removed");
    assert_eq!((observer.data_version(), observer.schema_version()), (data, schema), "no commit");
}

#[test]
fn real_packed_hlc_refused_before_any_write() {
    // A nonintegral REAL stays REAL under INTEGER affinity, so the refusal names it as quote() prints it.
    assert_non_integer_packed_refused("real_hlc", Value::Real(0.5), "0.5");
}

#[test]
fn blob_packed_hlc_refused_before_any_write() {
    // A BLOB is never an INTEGER. quote() prints it as a hexadecimal literal.
    assert_non_integer_packed_refused("blob_hlc", Value::Blob(vec![0x01]), "X'01'");
}

#[test]
fn first_non_integer_packed_row_in_rowid_order_is_reported() {
    // Two refused rows, the REAL inserted first and the TEXT second. The diagnostic is the first offending row
    // in rowid order, so it names the REAL's value and not the TEXT's.
    let db = TempDb::new("rowid_order");
    refused_packed_estate(&db.0, &[Value::Real(0.5), Value::Text("abc".into())]);
    let storage = storage_at(&db.0);
    #[cfg(feature = "test-support")]
    let changes = storage.repair_connection_total_changes();
    let err = storage.repair_audit_chronology(REPAIR_NOW_MS).expect_err("a non-INTEGER packed hlc is refused");
    assert!(matches!(&err, StorageError::CorruptStoredValue { table, column, stored_text }
        if table == "_storagekit_audit" && column == "hlc" && stored_text == "0.5"),
        "the first offending row in rowid order is named: {err:?}");
    #[cfg(feature = "test-support")]
    assert_eq!(storage.repair_connection_total_changes(), changes, "the repair connection changes no row");
}

#[test]
fn view_named_audit_table_refused_before_any_write() {
    // `_storagekit_audit` is a VIEW over a renamed real table that carries every required column. A view is not
    // the audit table, so the repair refuses it as a missing table. The estate is otherwise repairable: the
    // sentinel row is eligible, so the refusal is the only thing that stops a write. No index is built, which keeps
    // the rename free of index definitions. Nothing is written: the view stays a view, the base row keeps its zero
    // components, the repair connection changes no row, and the observer sees no commit.
    let db = TempDb::new("view");
    let conn = raw(&db.0);
    conn.execute_batch(LEGACY_TABLE).expect("legacy audit table");
    let (sentinel, _) = insert_legacy(&conn, Some(packed(at(1_000_000_000, 0, 1))));
    add_components(&conn, false);
    conn.execute_batch(
        r#"ALTER TABLE "_storagekit_audit" RENAME TO "_storagekit_audit_base";
           CREATE VIEW "_storagekit_audit" AS SELECT * FROM "_storagekit_audit_base""#,
    )
    .expect("a view named _storagekit_audit over the renamed table");
    drop(conn);

    let storage = storage_at(&db.0);
    let observer = Observer::open(&db.0);
    let (data, schema) = (observer.data_version(), observer.schema_version());
    #[cfg(feature = "test-support")]
    let changes = storage.repair_connection_total_changes();
    let err = storage.repair_audit_chronology(REPAIR_NOW_MS).expect_err("a view named _storagekit_audit is refused");
    assert!(matches!(&err, StorageError::InvalidQuery { detail } if detail == "missing audit table _storagekit_audit"),
        "exact view refusal: {err:?}");
    #[cfg(feature = "test-support")]
    assert_eq!(storage.repair_connection_total_changes(), changes, "the repair connection changes no row");

    let conn = raw(&db.0);
    let kind: String = conn
        .query_row("SELECT type FROM sqlite_master WHERE name = '_storagekit_audit'", [], |r| r.get(0))
        .expect("the object named _storagekit_audit");
    assert_eq!(kind, "view", "the view is left in place");
    assert_eq!(
        stored_in(&conn, "_storagekit_audit_base", sentinel),
        (Value::Integer(packed(at(1_000_000_000, 0, 1))), Some(0), Some(0), Some(0)),
        "the eligible row is not written"
    );
    assert_eq!((observer.data_version(), observer.schema_version()), (data, schema), "no commit");
}

#[test]
fn missing_audit_table_refused_before_any_write() {
    // No audit table: the repair refuses with a structured error and creates nothing. The file gains no
    // table, and neither the data version nor the schema version moves.
    let db = TempDb::new("no_table");
    let storage = storage_at(&db.0);
    let observer = Observer::open(&db.0);
    let (data, schema) = (observer.data_version(), observer.schema_version());
    let err = storage.repair_audit_chronology(REPAIR_NOW_MS).expect_err("no audit table");
    assert!(matches!(&err, StorageError::InvalidQuery { detail }
        if detail.contains("_storagekit_audit")), "missing table diagnostic: {err:?}");
    assert!(!observer.audit_table_present(), "the refusal creates no audit table");
    assert_eq!((observer.data_version(), observer.schema_version()), (data, schema), "no commit");
}

#[test]
fn missing_required_column_refused_before_any_write() {
    // event_id and row_id are invariant columns, which the repair never adds. A table missing both is refused
    // in one structured error that names them in required order, the same text the Swift port reports. The
    // refusal adds no column, and the row and the column list are unchanged. A table without the split
    // columns is not refused; the repair adds them (see push1_missing_split_subsets_recover_entire_tuple).
    let db = TempDb::new("no_column");
    let conn = raw(&db.0);
    conn.execute_batch(LEGACY_TABLE).expect("legacy audit table");
    insert_legacy(&conn, Some(packed(at(1_000_000_000, 0, 1))));
    conn.execute_batch(
        r#"ALTER TABLE "_storagekit_audit" RENAME COLUMN "event_id" TO "event_id_gone";
           ALTER TABLE "_storagekit_audit" RENAME COLUMN "row_id" TO "row_id_gone""#,
    )
    .expect("the invariant columns are absent");
    drop(conn);

    let storage = storage_at(&db.0);
    let observer = Observer::open(&db.0);
    let (data, schema) = (observer.data_version(), observer.schema_version());
    let err = storage.repair_audit_chronology(REPAIR_NOW_MS).expect_err("the invariant columns are missing");
    assert!(matches!(&err, StorageError::InvalidQuery { detail }
        if detail == "_storagekit_audit missing required columns: event_id, row_id"),
        "every missing invariant column in one diagnostic, in required order: {err:?}");
    assert!(
        !observer.audit_columns().iter().any(|c| c == "physical_time"),
        "the refusal adds no column: {:?}",
        observer.audit_columns()
    );
    assert_eq!(observer.audit_rows(), 1, "the row is untouched");
    assert_eq!((observer.data_version(), observer.schema_version()), (data, schema), "no commit");
}
