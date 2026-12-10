//! open_existing on SQLite: the ledger reads and the registration rules.

use crate::common::ScratchDir;
use persistence_kit::error::StorageError;
use persistence_kit::schema::SchemaDeclaration;
use persistence_kit::Storage;
use super::support::*;
use super::support_registration::*;
use super::support_assertions::*;

/// A raw table with no migration ledger is version zero, not a backend failure.
#[test]
fn sqlite_open_existing_ledger_missing_refuses_version_one() {
    let dir = ScratchDir::new("oex_missing_ledger");
    let path = dir.file("estate.sqlite");
    let reader = sqlite_at(&path);
    let raw = persistence_kit::sqlite_open_v2(&path, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)
        .unwrap().unwrap();
    raw.execute_batch(LEGACY_DDL).unwrap();
    let before = sqlite_table_names(&path);
    let schema = SchemaDeclaration::new("k", 1, vec![legacy_table()]);
    assert_eq!(reader.open_existing(&schema), Err(StorageError::ConstraintViolation {
        detail: "frozen schema requires migration: k".into(),
    }));
    assert_eq!(sqlite_table_names(&path), before, "no ledger is created");
}

/// An empty version-zero declaration can register without creating a ledger.
#[test]
fn sqlite_open_existing_ledger_missing_accepts_empty_version_zero() {
    let dir = ScratchDir::new("oex_missing_ledger_zero");
    let path = dir.file("estate.sqlite");
    let reader = sqlite_at(&path);
    assert_eq!(reader.open_existing(&SchemaDeclaration::new("k", 0, vec![])), Ok(()));
    assert!(sqlite_table_names(&path).is_empty());
}

/// An absent kit in a valid ledger also reads version zero.
#[test]
fn sqlite_open_existing_ledger_unknown_kit_reads_zero() {
    let reader = sqlite_scratch("oex_unknown_kit");
    reader.open(&stamp_legacy(3)).unwrap();
    assert_eq!(reader.open_existing(&SchemaDeclaration::new("unknown", 0, vec![])), Ok(()));
}

/// SQLite permits text in an INTEGER column. A malformed ledger version must
/// return its decoding error rather than being treated as an unknown kit.
#[test]
fn sqlite_open_existing_ledger_corrupt_version_returns_read_error() {
    let dir = ScratchDir::new("oex_corrupt_ledger");
    let path = dir.file("estate.sqlite");
    let reader = sqlite_at(&path);
    let raw = persistence_kit::sqlite_open_v2(&path, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)
        .unwrap().unwrap();
    raw.execute_batch(
        "CREATE TABLE _storagekit_migrations (kit_id TEXT PRIMARY KEY, version INTEGER); \
         INSERT INTO _storagekit_migrations VALUES ('k', 'not-an-integer')",
    ).unwrap();
    let result = reader.open_existing(&SchemaDeclaration::new("k", 1, vec![]));
    assert!(matches!(&result, Err(StorageError::BackendError { underlying })
        if underlying.contains("version") && underlying.contains("Invalid column type")),
        "a non-missing-table ledger read error must propagate, got {result:?}");
}

/// Only a catalog object of type `table` is the ledger. A view with the
/// ledger's name is not, so the estate reads version zero and a version-one
/// declaration needs migration, as in the Swift port.
#[test]
fn sqlite_open_existing_ledger_view_reads_as_missing_ledger() {
    let dir = ScratchDir::new("oex_ledger_view");
    let path = dir.file("estate.sqlite");
    let reader = sqlite_at(&path);
    let raw = persistence_kit::sqlite_open_v2(&path, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)
        .unwrap().unwrap();
    raw.execute_batch(
        "CREATE VIEW _storagekit_migrations AS SELECT 'k' AS kit_id, 1 AS version",
    ).unwrap();
    assert_eq!(reader.open_existing(&SchemaDeclaration::new("k", 1, vec![])), Err(StorageError::ConstraintViolation {
        detail: "frozen schema requires migration: k".into(),
    }));
}

// ─────────────────────────────────────────────────────────────────
// SQLite
// ─────────────────────────────────────────────────────────────────

/// On a second storage over the same file, `open_existing` registers the raw
/// table. It runs no DDL and changes no table in the catalog, and reads decode
/// `body` as text.
#[test]
fn sqlite_open_existing_registers_a_raw_table_without_ddl_or_a_catalog_change() {
    let dir = ScratchDir::new("oex_sqlite_raw_table");
    let path = dir.file("estate.sqlite");
    write_legacy_estate(&sqlite_at(&path));
    let before = sqlite_table_names(&path);

    let reader = sqlite_at(&path);
    reader.open_existing(&legacy_at(3)).expect("the frozen declaration registers read-only");

    assert_eq!(
        sqlite_table_names(&path),
        before,
        "open_existing must change no table in the catalog"
    );
    assert_body_decodes_as_text(&reader);
}

/// A ledger at version 2 refuses a declaration at version 3.
#[test]
fn sqlite_open_existing_refuses_a_ledger_at_another_version() {
    let storage = sqlite_scratch("oex_sqlite_ledger");
    assert_ledger_mismatch_refused(&*storage);
}

/// A declared table the estate lacks is refused.
#[test]
fn sqlite_open_existing_refuses_a_declared_table_the_estate_lacks() {
    let storage = sqlite_scratch("oex_sqlite_missing");
    assert_missing_table_refused(&*storage);
}

/// A declared column whose type differs from the stored one is refused.
#[test]
fn sqlite_open_existing_refuses_a_column_whose_type_differs() {
    let storage = sqlite_scratch("oex_sqlite_type");
    assert_column_type_mismatch_refused(&*storage);
}

/// `open_existing` does not refuse a table another kit registered with a different
/// layout. It applies SQLite's existing rule, which keeps the first registration,
/// so the owner's layout stays registered. See
/// `assert_cross_kit_registration_follows_the_backend_rule`.
#[test]
fn sqlite_open_existing_keeps_the_first_registration_of_a_table_another_kit_owns() {
    let storage = sqlite_scratch("oex_sqlite_cross");
    assert_cross_kit_registration_follows_the_backend_rule(&*storage, true);
}

/// After `open_existing`, `legacy` is present. A later hop under kit `legacy` at
/// version 4 that drops it leaves it absent.
#[test]
fn sqlite_open_existing_then_a_later_hop_drops_the_table() {
    let dir = ScratchDir::new("oex_sqlite_drop");
    let path = dir.file("estate.sqlite");
    write_legacy_estate(&sqlite_at(&path));

    let reader = sqlite_at(&path);
    reader.open_existing(&legacy_at(3)).expect("the frozen declaration registers read-only");
    assert_later_hop_drops_the_registered_table(&reader);
}
