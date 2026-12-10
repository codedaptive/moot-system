//! table_exists on PostgreSQL.

use crate::common::TestDatabase;
use persistence_kit::error::StorageError;
use persistence_kit::schema::{Migration, SchemaDeclaration, SchemaOperation};
use persistence_kit::Storage;
use super::support::*;
use super::support_assertions::*;

// ─────────────────────────────────────────────────────────────────
// PostgreSQL. Live only when PERSISTENCEKIT_PG_URL names a scratch server.
// Without it each test returns at once and passes, as the other PostgreSQL
// suites do, or fails when POSTGRES_TEST_REQUIRED is "1" (`common::pg_base_url`).
// ─────────────────────────────────────────────────────────────────

/// A declared, opened table is present.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn pg_table_exists_is_true_for_a_declared_present_table() {
    let Some(db) = TestDatabase::from_env("pg_table_exists_present") else { return };
    let storage = storage_at(&db);
    assert_declared_table_is_present(&storage);
}

/// An absent name answers false.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn pg_table_exists_is_false_for_an_absent_name() {
    let Some(db) = TestDatabase::from_env("pg_table_exists_absent") else { return };
    let storage = storage_at(&db);
    assert_absent_name_is_absent(&storage);
}

/// A table dropped by a later hop of its own kit answers false.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn pg_table_exists_is_false_after_a_hop_drops_the_table() {
    let Some(db) = TestDatabase::from_env("pg_table_exists_dropped") else { return };
    let storage = storage_at(&db);
    assert_table_dropped_by_own_hop_is_absent(&storage);
}

/// A table that a raw statement creates, and no declaration names, answers true.
/// The declared table `t` is the control.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn pg_table_exists_is_true_for_a_present_undeclared_table() {
    let Some(db) = TestDatabase::from_env("pg_table_exists_undeclared") else { return };
    let storage = storage_at(&db);
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    let raw = SchemaDeclaration::new(KIT, 2, vec![]).with_migrations(vec![Migration {
        from_version: 1,
        to_version: 2,
        operations: vec![SchemaOperation::Custom {
            sqlite: Some(RAW_T_DDL.to_string()),
            postgresql: Some(RAW_T_DDL.to_string()),
        }],
    }]);
    storage.migrate(&raw).expect("the raw hop creates raw_t");
    assert_eq!(storage.table_exists("raw_t"), Ok(true), "a raw table no declaration names is present");
    assert_eq!(storage.table_exists("t"), Ok(true), "control: the declared table is present");
}

/// A view and an index are not base tables, so both answer false.
#[test]
fn pg_table_exists_is_false_for_a_view_and_for_an_index() {
    let Some(db) = TestDatabase::from_env("pg_table_exists_view_index") else { return };
    let storage = storage_at(&db);
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    let objects = SchemaDeclaration::new(KIT, 2, vec![]).with_migrations(vec![Migration {
        from_version: 1,
        to_version: 2,
        operations: vec![
            SchemaOperation::Custom {
                sqlite: Some(VIEW_V_DDL.to_string()),
                postgresql: Some(VIEW_V_DDL.to_string()),
            },
            SchemaOperation::Custom {
                sqlite: Some(INDEX_T_ID_DDL.to_string()),
                postgresql: Some(INDEX_T_ID_DDL.to_string()),
            },
        ],
    }]);
    storage.migrate(&objects).expect("the hop creates a view and an index");
    assert_eq!(storage.table_exists("v"), Ok(false), "a view is not a base table");
    assert_eq!(storage.table_exists("idx_t_id"), Ok(false), "an index is not a base table");
    assert_eq!(storage.table_exists("t"), Ok(true), "control: the base table t is present");
}

/// The lookup is case-sensitive, so `T` does not find `t`.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn pg_table_exists_is_case_sensitive() {
    let Some(db) = TestDatabase::from_env("pg_table_exists_case") else { return };
    let storage = storage_at(&db);
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    assert_eq!(storage.table_exists("t"), Ok(true), "control: the lowercase name is present");
    assert_eq!(storage.table_exists("T"), Ok(false), "PostgreSQL quotes the name, so T is not t");
}

/// Invalid identifiers are refused by name.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn pg_table_exists_refuses_an_invalid_identifier() {
    let Some(db) = TestDatabase::from_env("pg_table_exists_invalid") else { return };
    let storage = storage_at(&db);
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    assert_invalid_identifiers_are_refused(&storage);
}

/// The reserved prefix is refused exactly. The upper-case spelling is not reserved
/// here, so it is only looked up, and no table of that name exists.
#[test]
fn pg_table_exists_refuses_the_reserved_prefix_case_sensitively() {
    let Some(db) = TestDatabase::from_env("pg_table_exists_reserved") else { return };
    let storage = storage_at(&db);
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    assert_eq!(storage.table_exists("_storagekit_meta"), Err(reserved("_storagekit_meta")));
    assert_eq!(
        storage.table_exists("_STORAGEKIT_meta"),
        Ok(false),
        "the reserved check is exact on PostgreSQL, so this name is only looked up"
    );
}

/// A closed pool answers `BackendUnavailable`, never `false`.
#[test]
fn pg_table_exists_returns_backend_unavailable_after_close() {
    let Some(db) = TestDatabase::from_env("pg_table_exists_closed") else { return };
    let storage = storage_at(&db);
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    storage.close().expect("close");
    let closed = storage.table_exists("t");
    assert!(
        matches!(closed, Err(StorageError::BackendUnavailable { .. })),
        "a closed pool must not answer false: {closed:?}"
    );
}
