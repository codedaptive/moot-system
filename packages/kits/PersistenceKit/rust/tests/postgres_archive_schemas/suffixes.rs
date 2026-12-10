//! A taken archived name, type name or array type name is suffixed.

use crate::common;
use common::TestDatabase;
use persistence_kit::sql_quoting::{quote_identifier, quote_string_literal};
use persistence_kit::ARCHIVE_SCHEMA_NAME;
use super::support::*;
use super::support_catalog::*;

/// A name already taken in `moot_archive` is not overwritten: the relation
/// that would take it gets `_2`, and the table that holds the name keeps its
/// row and its columns.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn a_taken_archived_name_is_suffixed_and_the_existing_table_is_untouched() {
    let Some(db) = TestDatabase::from_env("a_taken_archived_name_is_suffixed_and_the_existing_table_is_untouched")
    else {
        return;
    };
    let mut c = raw(&db);
    create_items(&mut c, OLD_FORM_SIMPLE, &["alpha"]);
    // The first relation in sorted order is the meta table; its name is the
    // one a table already holds in the archive.
    let meta = "_storagekit_meta";
    run(
        &mut c,
        &format!(
            "CREATE TABLE {}.{} (\"key\" TEXT PRIMARY KEY, \"value\" TEXT NOT NULL); \
             INSERT INTO {}.{} VALUES ('schema_version:persistence-kit', '1')",
            quote_identifier(OLD_FORM_SIMPLE),
            quote_identifier(meta),
            quote_identifier(OLD_FORM_SIMPLE),
            quote_identifier(meta),
        ),
    );
    let taken = archived_name(&mut c, OLD_FORM_SIMPLE, meta);
    run(
        &mut c,
        &format!(
            "CREATE SCHEMA {arch}; CREATE TABLE {arch}.{t} (\"x\" TEXT); INSERT INTO {arch}.{t} VALUES ('keep')",
            arch = quote_identifier(ARCHIVE_SCHEMA_NAME),
            t = quote_identifier(&taken),
        ),
    );

    let got = archive(&db);

    assert_eq!(got[0].source_name, meta, "the meta table is the first relation archived");
    assert_eq!(got[0].archived_name, format!("{taken}_2"), "the taken name gets the _2 suffix");
    for r in got.iter().skip(1) {
        assert_eq!(
            r.archived_name,
            archived_name(&mut c, &r.source_schema, &r.source_name),
            "{}.{} keeps its plain name",
            r.source_schema,
            r.source_name,
        );
    }
    assert_eq!(
        rows(&mut c, &format!("SELECT \"x\" FROM {}", in_archive(&taken))),
        ["keep"],
        "the pre-existing table keeps its row",
    );
    assert_eq!(
        rows(
            &mut c,
            &format!(
                "SELECT column_name::text FROM information_schema.columns \
                 WHERE table_schema = {} AND table_name = {} ORDER BY column_name",
                quote_string_literal(ARCHIVE_SCHEMA_NAME),
                quote_string_literal(&taken),
            ),
        ),
        ["x"],
        "the pre-existing table keeps its columns",
    );
    assert_eq!(
        rows(&mut c, &format!("SELECT \"key\", \"value\" FROM {}", in_archive(&format!("{taken}_2")))),
        ["schema_version:persistence-kit|1"],
        "the moved meta table reads back under its suffixed name",
    );
    let manifest = manifest_rows(&mut c);
    assert!(
        manifest.contains(&format!("{OLD_FORM_SIMPLE}|{meta}|{taken}_2|r")),
        "the manifest records the suffixed name: {manifest:?}",
    );
}

/// A type that is not a relation also holds a name. A domain named like the
/// archived name of `items` is already in `moot_archive`: moving the table
/// there under that name would collide with the domain, because a table brings
/// its row type, which takes the table's name. So `items` gets `_2`, the domain
/// is untouched, and the moved table reads back its rows. Without the type
/// check the move fails on the row type.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn a_taken_type_name_is_suffixed() {
    let Some(db) = TestDatabase::from_env("a_taken_type_name_is_suffixed") else {
        return;
    };
    let mut c = raw(&db);
    create_items(&mut c, OLD_FORM_SIMPLE, &["alpha", "beta"]);
    let taken = archived_name(&mut c, OLD_FORM_SIMPLE, "items");
    run(
        &mut c,
        &format!(
            "CREATE SCHEMA {arch}; CREATE DOMAIN {arch}.{t} AS TEXT",
            arch = quote_identifier(ARCHIVE_SCHEMA_NAME),
            t = quote_identifier(&taken),
        ),
    );

    let got = archive(&db);

    let items = got.iter().find(|r| r.source_name == "items").expect("the items table is archived");
    assert_eq!(items.archived_name, format!("{taken}_2"), "the name held by a type gets the _2 suffix");
    for r in got.iter().filter(|r| r.source_name != "items") {
        assert_eq!(
            r.archived_name,
            archived_name(&mut c, &r.source_schema, &r.source_name),
            "{}.{} keeps its plain name",
            r.source_schema,
            r.source_name,
        );
    }
    assert_eq!(
        rows(
            &mut c,
            &format!(
                "SELECT t.typtype::text || '|' || t.typname::text FROM pg_type t \
                 JOIN pg_namespace n ON n.oid = t.typnamespace \
                 WHERE n.nspname = {} AND t.typname = {}",
                quote_string_literal(ARCHIVE_SCHEMA_NAME),
                quote_string_literal(&taken),
            ),
        ),
        [format!("d|{taken}")],
        "the domain is untouched: still a domain of that name in moot_archive",
    );
    assert_eq!(
        rows(
            &mut c,
            &format!("SELECT \"label\" FROM {} ORDER BY \"label\"", in_archive(&format!("{taken}_2"))),
        ),
        ["alpha", "beta"],
        "the moved table reads back its rows under the suffixed name",
    );
    let manifest = manifest_rows(&mut c);
    assert!(
        manifest.contains(&format!("{OLD_FORM_SIMPLE}|items|{taken}_2|r")),
        "the manifest records the suffixed name: {manifest:?}",
    );
}

/// A table brings an array type named `_<table name>` along with its row type.
/// A domain named `_` + the archived name of `items` is already in
/// `moot_archive`: moving the table there under that name would collide with
/// the array type, so the name is taken even though no relation or type holds
/// it. `items` gets `_2`, the domain is untouched, and the moved table reads
/// back its rows. Without the array-type check the move fails and the archive
/// can never finish.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn a_taken_array_type_name_is_suffixed() {
    let Some(db) = TestDatabase::from_env("a_taken_array_type_name_is_suffixed") else {
        return;
    };
    let mut c = raw(&db);
    create_items(&mut c, OLD_FORM_SIMPLE, &["alpha", "beta"]);
    let base = archived_name(&mut c, OLD_FORM_SIMPLE, "items");
    let array_type = format!("_{base}");
    run(
        &mut c,
        &format!(
            "CREATE SCHEMA {arch}; CREATE DOMAIN {arch}.{t} AS TEXT",
            arch = quote_identifier(ARCHIVE_SCHEMA_NAME),
            t = quote_identifier(&array_type),
        ),
    );

    let got = archive(&db);

    let items = got.iter().find(|r| r.source_name == "items").expect("the items table is archived");
    assert_eq!(items.archived_name, format!("{base}_2"), "the name whose array type is held gets the _2 suffix");
    assert_eq!(
        rows(
            &mut c,
            &format!(
                "SELECT t.typtype::text || '|' || t.typname::text FROM pg_type t \
                 JOIN pg_namespace n ON n.oid = t.typnamespace \
                 WHERE n.nspname = {} AND t.typname = {}",
                quote_string_literal(ARCHIVE_SCHEMA_NAME),
                quote_string_literal(&array_type),
            ),
        ),
        [format!("d|{array_type}")],
        "the domain is untouched: still a domain of that name in moot_archive",
    );
    assert_eq!(
        rows(
            &mut c,
            &format!("SELECT \"label\" FROM {} ORDER BY \"label\"", in_archive(&format!("{base}_2"))),
        ),
        ["alpha", "beta"],
        "the moved table reads back its rows under the suffixed name",
    );
    let manifest = manifest_rows(&mut c);
    assert!(
        manifest.contains(&format!("{OLD_FORM_SIMPLE}|items|{base}_2|r")),
        "the manifest records the suffixed name: {manifest:?}",
    );
}
