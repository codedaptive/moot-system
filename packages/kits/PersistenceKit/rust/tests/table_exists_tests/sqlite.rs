//! table_exists on SQLite.

#[cfg(feature = "test-support")]
use persistence_kit::error::StorageError;
use persistence_kit::schema::{Migration, SchemaDeclaration};
use persistence_kit::Storage;
use super::support::*;
use super::support_assertions::*;

// ─────────────────────────────────────────────────────────────────
// SQLite
// ─────────────────────────────────────────────────────────────────

/// A declared, opened table is present.
#[test]
fn sqlite_table_exists_is_true_for_a_declared_present_table() {
    let storage = sqlite_scratch("tex_sqlite_present");
    assert_declared_table_is_present(&*storage);
}

/// An absent name answers false.
#[test]
fn sqlite_table_exists_is_false_for_an_absent_name() {
    let storage = sqlite_scratch("tex_sqlite_absent");
    assert_absent_name_is_absent(&*storage);
}

/// A table dropped by a later hop of its own kit answers false.
#[test]
fn sqlite_table_exists_is_false_after_a_hop_drops_the_table() {
    let storage = sqlite_scratch("tex_sqlite_dropped");
    assert_table_dropped_by_own_hop_is_absent(&*storage);
}

/// A table that a raw statement creates, and no declaration names, answers true.
/// The declared table `t` is the control.
#[test]
fn sqlite_table_exists_is_true_for_a_present_undeclared_table() {
    let storage = sqlite_scratch("tex_sqlite_undeclared");
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    let raw = SchemaDeclaration::new(KIT, 2, vec![]).with_migrations(vec![Migration {
        from_version: 1,
        to_version: 2,
        operations: vec![sqlite_only(RAW_T_DDL)],
    }]);
    storage.migrate(&raw).expect("the raw hop creates raw_t");
    assert_eq!(storage.table_exists("raw_t"), Ok(true), "a raw table no declaration names is present");
    assert_eq!(storage.table_exists("t"), Ok(true), "control: the declared table is present");
}

/// Kit `tx` declares `t`, and another kit's hop drops it with raw SQL. The
/// declaration stays registered, and `t` is physically absent, so the answer is
/// false.
///
/// The drop is raw SQL, not `DropTable`, so the case does not depend on how a
/// `DropTable` from another kit is handled.
#[test]
fn sqlite_table_exists_is_false_for_a_declared_table_that_is_physically_absent() {
    let storage = sqlite_scratch("tex_sqlite_declared_absent");
    storage.open(&schema(1, vec![table("t")])).expect("kit tx declares t");
    assert_eq!(storage.table_exists("t"), Ok(true), "control: t is present before the drop");
    let other = SchemaDeclaration::new(OTHER_KIT, 2, vec![]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![sqlite_only(r#"DROP TABLE "t""#)],
        },
    ]);
    storage.migrate(&other).expect("kit tx_other's hop drops t with raw SQL");
    assert_eq!(
        storage.table_exists("t"),
        Ok(false),
        "a declared table that is physically absent answers false"
    );
}

/// A view and an index are not base tables, so both answer false.
#[test]
fn sqlite_table_exists_is_false_for_a_view_and_for_an_index() {
    let storage = sqlite_scratch("tex_sqlite_view_index");
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    let objects = SchemaDeclaration::new(KIT, 2, vec![]).with_migrations(vec![Migration {
        from_version: 1,
        to_version: 2,
        operations: vec![sqlite_only(VIEW_V_DDL), sqlite_only(INDEX_T_ID_DDL)],
    }]);
    storage.migrate(&objects).expect("the hop creates a view and an index");
    assert_eq!(storage.table_exists("v"), Ok(false), "a view is not a base table");
    assert_eq!(storage.table_exists("idx_t_id"), Ok(false), "an index is not a base table");
    assert_eq!(storage.table_exists("t"), Ok(true), "control: the base table t is present");
}

/// The lookup folds ASCII case, so `T` finds the table `t`.
#[test]
fn sqlite_table_exists_folds_ascii_case() {
    let storage = sqlite_scratch("tex_sqlite_case");
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    assert_eq!(storage.table_exists("T"), Ok(true), "SQLite folds ASCII case on lookup");
}

/// Invalid identifiers are refused by name, before any lookup.
#[test]
fn sqlite_table_exists_refuses_an_invalid_identifier() {
    let storage = sqlite_scratch("tex_sqlite_invalid");
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    assert_invalid_identifiers_are_refused(&*storage);
}

/// The reserved prefix is refused in any ASCII case. SQLite folds case on lookup,
/// so the upper-case spelling is reserved too.
#[test]
fn sqlite_table_exists_refuses_the_reserved_prefix_in_any_ascii_case() {
    let storage = sqlite_scratch("tex_sqlite_reserved");
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    assert_eq!(storage.table_exists("_storagekit_meta"), Err(reserved("_storagekit_meta")));
    assert_eq!(
        storage.table_exists("_STORAGEKIT_meta"),
        Err(reserved("_STORAGEKIT_meta")),
        "the reserved check is ASCII case-insensitive on SQLite"
    );
}

/// A failed catalog read is an error, never `false`. SQLite's `close()` is a no-op,
/// so the failure comes from the test seam
/// `SqliteStorage::fail_next_catalog_read_for_test`. The seam fails the next
/// catalog statement of `table_exists` only, so the call after it answers
/// normally.
#[cfg(feature = "test-support")]
#[test]
fn sqlite_table_exists_returns_a_failed_catalog_read_as_an_error_not_false() {
    let storage = sqlite_scratch("tex_sqlite_catalog_fail");
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    storage.fail_next_catalog_read_for_test();
    let failed = storage.table_exists("t");
    assert!(
        matches!(failed, Err(StorageError::BackendError { .. })),
        "a failed catalog read must be BackendError, not Ok(false): {failed:?}"
    );
    assert_eq!(storage.table_exists("t"), Ok(true), "the seam fails one read; the next read answers");
}

/// A name held only by a temp table answers false. A temp table lives in the temp
/// schema, and `main.sqlite_master` does not list it. An attached shard has the
/// same shape, but its attach window cannot be observed from a test, so this case
/// uses the temp table.
#[test]
fn sqlite_table_exists_ignores_a_temp_table_of_the_same_name() {
    let storage = sqlite_scratch("tex_sqlite_temp");
    let temp_hop = Migration {
        from_version: 0,
        to_version: 1,
        operations: vec![sqlite_only(TEMP_S_DDL)],
    };
    storage
        .open(&schema(1, vec![table("t")]).with_migrations(vec![temp_hop]))
        .expect("the hop creates temp table s");
    assert_eq!(storage.table_exists("s"), Ok(false), "a temp table is not a table of main");
    assert_eq!(storage.table_exists("t"), Ok(true), "control: main's t is present");
}
