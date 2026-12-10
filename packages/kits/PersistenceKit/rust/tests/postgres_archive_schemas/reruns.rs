//! A failed archive moves nothing; a schema recreated after an archive is archived with a suffix.

use crate::common;
use common::TestDatabase;
use persistence_kit::sql_quoting::{quote_identifier, quote_string_literal};
use persistence_kit::{ARCHIVE_MANIFEST_TABLE_NAME, ARCHIVE_SCHEMA_NAME};
use super::support::*;
use super::support_catalog::*;

/// The archive is all or nothing. A manifest row already holds the base
/// archived name of `items` although no relation has that name (the taken-name
/// check does not read the manifest), so the archive renames and moves every
/// relation and then fails on the manifest's primary key. The failure comes
/// back as a backend error whose message starts with `archive: `, every
/// relation is still in its source schema under its original name with its
/// rows, the archive schema holds nothing but the manifest, and the manifest
/// holds only the row that was there.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn a_failed_archive_moves_nothing() {
    let Some(db) = TestDatabase::from_env("a_failed_archive_moves_nothing") else {
        return;
    };
    let mut c = raw(&db);
    create_items(&mut c, OLD_FORM_SIMPLE, &["alpha", "beta"]);
    let before = relations_in(&mut c, OLD_FORM_SIMPLE);
    assert!(before.len() >= 2, "the items table and its key index: {before:?}");
    let base = archived_name(&mut c, OLD_FORM_SIMPLE, "items");
    // The archive and its manifest as the archive itself creates them, with
    // one row that takes the base name of `items`.
    run(
        &mut c,
        &format!(
            "CREATE SCHEMA {arch}; \
             CREATE TABLE {arch}.{m} (\"archived_name\" TEXT PRIMARY KEY, \"source_schema\" TEXT NOT NULL, \
             \"source_name\" TEXT NOT NULL, \"relkind\" TEXT NOT NULL); \
             INSERT INTO {arch}.{m} VALUES ({name}, 'pk_elsewhere', 'gone', 'r')",
            arch = quote_identifier(ARCHIVE_SCHEMA_NAME),
            m = quote_identifier(ARCHIVE_MANIFEST_TABLE_NAME),
            name = quote_string_literal(&base),
        ),
    );
    let manifest_before = manifest_rows(&mut c);
    assert_eq!(manifest_before, [format!("pk_elsewhere|gone|{base}|r")], "the setup manifest holds one row");
    let archive_before = relations_in(&mut c, ARCHIVE_SCHEMA_NAME);

    let err = storage(&db).archive_estate_id_schemas().expect_err("the manifest insert violates its key");

    match &err {
        persistence_kit::StorageError::BackendError { underlying } => {
            assert!(underlying.starts_with("archive: "), "the error names the archive: {underlying}");
            assert!(underlying.contains("manifest"), "the failure is the manifest's key: {underlying}");
        }
        other => panic!("expected a backend error, got {other:?}"),
    }
    assert_eq!(relations_in(&mut c, OLD_FORM_SIMPLE), before, "every relation is back under its original name");
    assert_eq!(
        relations_in(&mut c, ARCHIVE_SCHEMA_NAME),
        archive_before,
        "nothing was left in moot_archive but the manifest and its key index",
    );
    assert_eq!(
        rows(
            &mut c,
            &format!(
                "SELECT \"label\", \"n\"::text FROM {}.\"items\" ORDER BY \"label\"",
                quote_identifier(OLD_FORM_SIMPLE),
            ),
        ),
        ["alpha|1", "beta|2"],
        "the table keeps its rows in place",
    );
    assert_eq!(manifest_rows(&mut c), manifest_before, "the manifest holds only the row that was there");
}

/// A schema re-created after an archive run is archived again, and its
/// relations get `_2`: the names the first run took are still held in the
/// archive, and the first run's tables are untouched.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn a_schema_recreated_after_an_archive_is_archived_with_a_suffix() {
    let Some(db) = TestDatabase::from_env("a_schema_recreated_after_an_archive_is_archived_with_a_suffix") else {
        return;
    };
    let mut c = raw(&db);
    create_items(&mut c, OLD_FORM_SIMPLE, &["alpha", "beta"]);
    let first = archive(&db);
    assert_eq!(first.len(), 2, "the items table and its key index: {first:?}");
    let items = archived_name(&mut c, OLD_FORM_SIMPLE, "items");

    // The schema is empty but still exists. Re-create its items table, with one row.
    run(
        &mut c,
        &format!(
            "CREATE TABLE {}.\"items\" (\"label\" TEXT PRIMARY KEY, \"n\" BIGINT NOT NULL); \
             INSERT INTO {}.\"items\" VALUES ('again', 9)",
            quote_identifier(OLD_FORM_SIMPLE),
            quote_identifier(OLD_FORM_SIMPLE),
        ),
    );

    let second = archive(&db);

    assert_eq!(second.len(), 2, "the re-created items table and its key index: {second:?}");
    for r in &second {
        let plain = archived_name(&mut c, &r.source_schema, &r.source_name);
        assert_eq!(r.archived_name, format!("{plain}_2"), "{}.{} gets the suffix", r.source_schema, r.source_name);
    }
    assert_eq!(
        rows(&mut c, &format!("SELECT \"label\", \"n\"::text FROM {}", in_archive(&items))),
        ["alpha|1", "beta|2"],
        "the first run's table is untouched",
    );
    assert_eq!(
        rows(&mut c, &format!("SELECT \"label\" FROM {}", in_archive(&format!("{items}_2")))),
        ["again"],
        "the re-created table sits beside it under the suffixed name",
    );
}
