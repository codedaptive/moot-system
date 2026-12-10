//! The migration ladder refuses holes and rolls back a failed hop; writes return affected counts.

use persistence_kit::error::StorageError;
use persistence_kit::schema::{ColumnDeclaration, Migration, SchemaDeclaration, SchemaOperation, TableDeclaration};
use persistence_kit::types::TypedValue;
use persistence_kit::{Column, Storage, StoragePredicate};
use std::collections::BTreeMap;
use super::support::*;

/// I-7 on PostgreSQL: a stored version inside the ladder with no hop
/// starting at it is refused before anything changes.
#[test]
fn postgres_ladder_hole_is_refused() {
    let Some(url) = url() else { return };
    let base = ladder_table(vec![ColumnDeclaration::uuid("id")]);
    let (storage, _) = open_with(&url, &SchemaDeclaration::new("PgLadderHole", 2, base.clone()));
    let holed = SchemaDeclaration::new("PgLadderHole", 4, base).with_migrations(vec![
        Migration { from_version: 1, to_version: 2, operations: vec![] },
        Migration { from_version: 3, to_version: 4, operations: vec![] },
    ]);
    let err = storage.migrate(&holed).expect_err("a hole is refused");
    eprintln!("postgres_ladder_hole_is_refused: {err:?}");
    // `ladder_hole_error` reports the stored version.
    assert!(matches!(err, StorageError::MigrationFailed { version: 2, .. }), "{err:?}");
    assert_eq!(storage.current_schema_version_for("PgLadderHole").unwrap(), 2, "nothing changed");
}

/// I-7 on PostgreSQL: hop 1 -> 2 commits; hop 2 -> 3 adds a column then
/// fails, so it rolls back whole (the column is not there) and reports
/// `MigrationFailed` for version 3; the version stays 2.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn postgres_failed_hop_rolls_back_and_earlier_hops_stay() {
    let Some(url) = url() else { return };
    let (storage, namespace) =
        open_with(&url, &SchemaDeclaration::new("PgFailedHop", 1, ladder_table(vec![ColumnDeclaration::uuid("id")])));
    let add = |name: &str| SchemaOperation::AddColumn {
        table: "hop_items".into(),
        column: ColumnDeclaration::text(name).nullable(),
    };
    let v3 = SchemaDeclaration::new("PgFailedHop", 3, ladder_table(vec![ColumnDeclaration::uuid("id")]))
        .with_migrations(vec![
            Migration { from_version: 1, to_version: 2, operations: vec![add("kept")] },
            Migration {
                from_version: 2,
                to_version: 3,
                operations: vec![
                    add("rolled_back"),
                    SchemaOperation::Custom { sqlite: None, postgresql: Some("SELECT 1/0".into()) },
                ],
            },
        ]);
    match storage.migrate(&v3) {
        Err(StorageError::MigrationFailed { version, .. }) => assert_eq!(version, 3),
        other => panic!("expected MigrationFailed for 3, got {other:?}"),
    }
    assert_eq!(storage.current_schema_version_for("PgFailedHop").unwrap(), 2, "hop 1 -> 2 stays committed");
    let mut client = postgres::Client::connect(&url, postgres::NoTls).expect("raw client");
    let columns: Vec<String> = client
        .query(
            "SELECT column_name FROM information_schema.columns WHERE table_schema = $1 AND table_name = 'hop_items' ORDER BY ordinal_position",
            &[&namespace],
        )
        .expect("columns")
        .iter()
        .map(|r| r.get(0))
        .collect();
    eprintln!("postgres_failed_hop_rolls_back_and_earlier_hops_stay: columns {columns:?}");
    assert_eq!(columns, vec!["id".to_string(), "kept".to_string()]);
    // The connection is usable after the rollback.
    assert_eq!(storage.current_schema_version().unwrap(), 2);
}

/// SPEC B-5, live: `update` and `delete` return the affected-row count, on
/// the pooled store and inside a transaction block. An update of 2 rows
/// returns 2, a delete of 2 rows returns 2, and one that matches nothing
#[test]
fn postgres_update_and_delete_return_the_affected_row_count() {
    let Some(url) = url() else { return };
    use persistence_kit::row_store::RowStore;
    use persistence_kit::IsolationLevel;
    let schema = SchemaDeclaration::new(
        "PostgresAffectedRowCount",
        1,
        vec![TableDeclaration::new(
            "items",
            vec![
                ColumnDeclaration::text("id"),
                ColumnDeclaration::text("tag"),
                ColumnDeclaration::text("note"),
            ],
            vec!["id".to_string()],
        )],
    );
    let (storage, _) = open_with(&url, &schema);
    let tag = |t: &str| StoragePredicate::Eq(Column::new("items", "tag"), TypedValue::Text(t.into()));
    let note = |n: &str| {
        let mut m = BTreeMap::new();
        m.insert("note".to_string(), TypedValue::Text(n.into()));
        m
    };
    let exercise = |rows: &dyn RowStore, label: &str| -> Result<(), StorageError> {
        for (id, t) in [("r1", "a"), ("r2", "a"), ("r3", "b")] {
            let mut m = BTreeMap::new();
            m.insert("id".to_string(), TypedValue::Text(id.into()));
            m.insert("tag".to_string(), TypedValue::Text(t.into()));
            m.insert("note".to_string(), TypedValue::Text("before".into()));
            rows.insert("items", m)?;
        }
        let updated = rows.update("items", note("after"), &tag("a"))?;
        let updated_none = rows.update("items", note("x"), &tag("none"))?;
        let deleted = rows.delete("items", &tag("a"))?;
        let deleted_again = rows.delete("items", &tag("a"))?;
        eprintln!("{label}: update {updated}, update-none {updated_none}, delete {deleted}, delete-again {deleted_again}");
        assert_eq!(updated, 2, "{label}: an update of 2 rows returns 2");
        assert_eq!(updated_none, 0, "{label}: an update of no row returns 0");
        assert_eq!(deleted, 2, "{label}: a delete of 2 rows returns 2");
        assert_eq!(deleted_again, 0, "{label}: a delete of no row returns 0");
        // Leave the table empty for the next pass.
        rows.delete("items", &tag("b"))?;
        Ok(())
    };
    exercise(storage.row_store().as_ref(), "pooled").expect("pooled pass");
    storage
        .transaction(IsolationLevel::Serializable, &mut |txn| exercise(txn.row_store().as_ref(), "transaction block"))
        .expect("transaction pass");
}
