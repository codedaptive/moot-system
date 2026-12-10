//! table_exists on InMemory.

use persistence_kit::schema::{Migration, SchemaDeclaration, SchemaOperation};
use persistence_kit::Storage;
use super::support::*;
use super::support_assertions::*;

// ─────────────────────────────────────────────────────────────────
// InMemory
// ─────────────────────────────────────────────────────────────────

/// A declared, opened table is present.
#[test]
fn inmemory_table_exists_is_true_for_a_declared_present_table() {
    assert_declared_table_is_present(&inmemory());
}

/// An absent name answers false.
#[test]
fn inmemory_table_exists_is_false_for_an_absent_name() {
    assert_absent_name_is_absent(&inmemory());
}

/// A table dropped by a later hop of its own kit answers false.
#[test]
fn inmemory_table_exists_is_false_after_a_hop_drops_the_table() {
    assert_table_dropped_by_own_hop_is_absent(&inmemory());
}

/// Kit `tx` declares `t`, and kit `tx_other` drops it with a `DropTable`. InMemory
/// has no raw SQL, so this is the only way to drop the table here. Kit `tx` then
/// opens again at its current version. `open` skips table creation when the kit is
/// already at that version (`open` in `inmemory/in_memory_storage/storage_impl.rs`, the `kit_current <
/// schema.version` gate), so `t` stays absent though `tx` still declares it. The
/// InMemory answer is false.
#[test]
fn inmemory_table_exists_is_false_for_a_declared_table_absent_after_an_open_at_the_current_version() {
    let storage = inmemory();
    storage.open(&schema(1, vec![table("t")])).expect("kit tx declares t");
    assert_eq!(storage.table_exists("t"), Ok(true), "control: t is present after kit tx opens");

    let drop_t = SchemaDeclaration::new(OTHER_KIT, 1, vec![]).with_migrations(vec![Migration {
        from_version: 0,
        to_version: 1,
        operations: vec![SchemaOperation::DropTable { name: "t".to_string() }],
    }]);
    storage.migrate(&drop_t).expect("kit tx_other drops t");
    storage
        .open(&schema(1, vec![table("t")]))
        .expect("kit tx reopens at its current version");
    assert_eq!(
        storage.table_exists("t"),
        Ok(false),
        "a declared table the store no longer holds answers false"
    );
}

/// The lookup is case-sensitive, so `T` does not find `t`.
#[test]
fn inmemory_table_exists_is_case_sensitive() {
    let storage = inmemory();
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    assert_eq!(storage.table_exists("t"), Ok(true), "control: the lowercase name is present");
    assert_eq!(storage.table_exists("T"), Ok(false), "InMemory keys are exact");
}

/// Invalid identifiers are refused by name.
#[test]
fn inmemory_table_exists_refuses_an_invalid_identifier() {
    let storage = inmemory();
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    assert_invalid_identifiers_are_refused(&storage);
}

/// The reserved prefix is refused exactly. The upper-case spelling is only looked
/// up, and no table of that name exists.
#[test]
fn inmemory_table_exists_refuses_the_reserved_prefix_case_sensitively() {
    let storage = inmemory();
    storage.open(&schema(1, vec![table("t")])).expect("kit declares t");
    assert_eq!(storage.table_exists("_storagekit_meta"), Err(reserved("_storagekit_meta")));
    assert_eq!(
        storage.table_exists("_STORAGEKIT_meta"),
        Ok(false),
        "the reserved check is exact on InMemory, so this name is only looked up"
    );
}
