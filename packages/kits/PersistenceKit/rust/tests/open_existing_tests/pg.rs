//! open_existing on PostgreSQL: the registration rules.

use crate::common::TestDatabase;
use persistence_kit::Storage;
use super::support::*;
use super::support_registration::*;
use super::support_assertions::*;

// ─────────────────────────────────────────────────────────────────
// PostgreSQL
// ─────────────────────────────────────────────────────────────────

/// On a second storage over the same database, `open_existing` registers the raw
/// table. It runs no DDL and changes no table in the catalog, and reads decode
/// `body` as text.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn pg_open_existing_registers_a_raw_table_without_ddl_or_a_catalog_change() {
    let Some(db) = TestDatabase::from_env("pg_open_existing_raw_table") else { return };
    let writer = storage_at(&db);
    write_legacy_estate(&writer);
    let before = pg_table_names(&db);

    let reader = storage_at(&db);
    reader.open_existing(&legacy_at(3)).expect("the frozen declaration registers read-only");

    assert_eq!(pg_table_names(&db), before, "open_existing must change no table in the catalog");
    assert_body_decodes_as_text(&reader);
}

/// A ledger at version 2 refuses a declaration at version 3.
#[test]
fn pg_open_existing_refuses_a_ledger_at_another_version() {
    let Some(db) = TestDatabase::from_env("pg_open_existing_ledger") else { return };
    let storage = storage_at(&db);
    assert_ledger_mismatch_refused(&storage);
}

/// A declared table the estate lacks is refused.
#[test]
fn pg_open_existing_refuses_a_declared_table_the_estate_lacks() {
    let Some(db) = TestDatabase::from_env("pg_open_existing_missing") else { return };
    let storage = storage_at(&db);
    assert_missing_table_refused(&storage);
}

/// A declared column whose type differs from the stored one is refused.
#[test]
fn pg_open_existing_refuses_a_column_whose_type_differs() {
    let Some(db) = TestDatabase::from_env("pg_open_existing_type") else { return };
    let storage = storage_at(&db);
    assert_column_type_mismatch_refused(&storage);
}

/// `open_existing` does not refuse a table another kit registered with a different
/// layout. It applies PostgreSQL's existing rule, which replaces a same-named
/// declaration, so the caller's layout becomes the registered one. See
/// `assert_cross_kit_registration_follows_the_backend_rule`.
#[test]
fn pg_open_existing_replaces_the_registration_of_a_table_another_kit_owns() {
    let Some(db) = TestDatabase::from_env("pg_open_existing_cross") else { return };
    let storage = storage_at(&db);
    assert_cross_kit_registration_follows_the_backend_rule(&storage, false);
}

/// After `open_existing`, `legacy` is present. A later hop under kit `legacy` at
/// version 4 that drops it leaves it absent.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn pg_open_existing_then_a_later_hop_drops_the_table() {
    let Some(db) = TestDatabase::from_env("pg_open_existing_drop") else { return };
    write_legacy_estate(&storage_at(&db));

    let reader = storage_at(&db);
    reader.open_existing(&legacy_at(3)).expect("the frozen declaration registers read-only");
    assert_later_hop_drops_the_registered_table(&reader);
}
