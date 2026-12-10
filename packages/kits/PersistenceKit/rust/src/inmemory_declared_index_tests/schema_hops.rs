//! Column drops and index hops keep the declared index exact.

use super::mutation_sites::assert_source_found;
use super::scan_helpers::{all_rows, hop, query_counted, query_rows, scan};
use super::support::{ITEMS, SOURCE_IDX, ab_index, eq, items_store, items_store_with, items_table, note_index, schema_v1, source_index, text};
use crate::error::StorageError;
use crate::schema::{ColumnDeclaration, IndexDeclaration, SchemaOperation};
use crate::storage::Storage;

#[test]
fn drop_column_of_an_indexed_column_finds_nothing() {
    let storage = items_store();
    storage
        .migrate(&hop(
            1,
            vec![SchemaOperation::DropColumn { table: ITEMS.to_string(), column_name: "source_id".to_string() }],
            vec![source_index(), ab_index()],
        ))
        .expect("drop the indexed column");
    let p = eq("source_id", text("s1"));
    let (rows, evaluated) = query_counted(&storage, &p);
    assert!(rows.is_empty(), "no row holds the dropped column");
    assert_eq!(rows, query_rows(&storage, ITEMS, &scan(&p)));
    assert_eq!(evaluated, 0);
    assert_eq!(all_rows(&storage, ITEMS).len(), 8);
}

#[test]
fn add_index_hop_on_a_populated_table_takes_the_index_path() {
    let storage = items_store();
    let p = eq("note", text("n0"));
    let (before, evaluated) = query_counted(&storage, &p);
    assert_eq!(evaluated, 8, "note is not indexed yet");
    storage
        .migrate(&hop(1, vec![SchemaOperation::AddIndex(note_index())], vec![source_index(), ab_index(), note_index()]))
        .expect("add an index");
    let (after, evaluated) = query_counted(&storage, &p);
    assert_eq!(after, before, "same rows, same order");
    assert_eq!(evaluated, 4, "the added index answers note: 4 candidates, not 8");
}

#[test]
fn add_index_hop_alone_registers_the_index() {
    // The schema's index list does not name the index: the hop registers it.
    let storage = items_store();
    storage
        .migrate(&hop(1, vec![SchemaOperation::AddIndex(note_index())], vec![source_index(), ab_index()]))
        .expect("add an index");
    let (_, evaluated) = query_counted(&storage, &eq("note", text("n1")));
    assert_eq!(evaluated, 4);
}

#[test]
fn drop_index_hop_returns_to_the_scan_with_the_same_results() {
    let storage = items_store();
    let p = eq("source_id", text("s1"));
    let (before, evaluated) = query_counted(&storage, &p);
    assert_eq!(evaluated, 2, "indexed before the drop");
    storage
        .migrate(&hop(1, vec![SchemaOperation::DropIndex { name: SOURCE_IDX.to_string() }], vec![ab_index()]))
        .expect("drop the index");
    let (after, evaluated) = query_counted(&storage, &p);
    assert_eq!(after, before, "same rows, same order");
    assert_eq!(evaluated, 8, "a dropped index is no longer used");
    let (_, evaluated) = query_counted(&storage, &eq("b", text("b2")));
    assert_eq!(evaluated, 2, "the other declared index stays");
}

#[test]
fn failed_hop_does_not_register_its_index() {
    let storage = items_store();
    // AddIndex registers, then AddColumn of a NOT NULL column without a
    // default on a populated table fails the hop: the state is restored.
    let result = storage.migrate(&hop(
        1,
        vec![
            SchemaOperation::AddIndex(note_index()),
            SchemaOperation::AddColumn { table: ITEMS.to_string(), column: ColumnDeclaration::text("required") },
        ],
        vec![source_index(), ab_index(), note_index()],
    ));
    assert!(matches!(result, Err(StorageError::MigrationFailed { .. })), "{result:?}");
    let (_, evaluated) = query_counted(&storage, &eq("note", text("n0")));
    assert_eq!(evaluated, 8, "the failed call registers nothing");
    assert_source_found(&storage, "s1", 2);
}

#[test]
fn reopen_at_the_current_version_registers_a_newly_declared_index() {
    let storage = items_store();
    let (_, evaluated) = query_counted(&storage, &eq("note", text("n0")));
    assert_eq!(evaluated, 8);
    storage
        .open(&schema_v1(items_table(), vec![source_index(), ab_index(), note_index()]))
        .expect("re-open at the current version");
    let (rows, evaluated) = query_counted(&storage, &eq("note", text("n0")));
    assert_eq!(rows.len(), 4);
    assert_eq!(evaluated, 4, "the re-open registered the new index");
}

#[test]
fn declared_index_on_an_absent_table_is_skipped() {
    let ghost = IndexDeclaration::new("idx_ghost", "ghost", vec!["x".to_string()]);
    let storage = items_store_with(items_table(), vec![ghost, source_index()]);
    let rows = storage.row_store();
    assert!(rows.query("ghost", None, &[], None, None).is_err(), "the index creates no table");
    assert_source_found(&storage, "s2", 2);
}
