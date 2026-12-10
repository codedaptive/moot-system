//! The archive moves both old forms with their indexes, identity and partitions, idempotently.

use crate::common;
use common::TestDatabase;
use persistence_kit::sql_quoting::{quote_identifier, quote_string_literal};
use persistence_kit::{ArchivedRelation, ARCHIVE_MANIFEST_TABLE_NAME, ARCHIVE_SCHEMA_NAME};
use super::support::*;
use super::support_catalog::*;

/// The gate for the move itself. Two schemas, one per old form, hold the
/// shapes the move has to get right: a meta table and a data table with a
/// secondary index (both forms), an identity table (`__ds_pk`, the dataset
/// shape), and a partitioned table with one partition. `pk_foo` and `moot`
/// hold tables that must stay as they are.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn moves_both_old_forms_with_indexes_identity_and_partitions() {
    let Some(db) = TestDatabase::from_env("moves_both_old_forms_with_indexes_identity_and_partitions") else {
        return;
    };
    let mut c = raw(&db);
    let (a, b) = (OLD_FORM_SIMPLE, OLD_FORM_HYPHENATED);
    let (a_s, b_s) = (quote_identifier(a), quote_identifier(b));

    // Schema A: the simple form. A meta table with one row, a data table with
    // two rows and a secondary index.
    run(
        &mut c,
        &format!(
            r#"CREATE SCHEMA {a_s};
               CREATE TABLE {a_s}."_storagekit_meta" ("key" TEXT PRIMARY KEY, "value" TEXT NOT NULL);
               INSERT INTO {a_s}."_storagekit_meta" VALUES ('schema_version:persistence-kit', '1');
               CREATE TABLE {a_s}."items" ("label" TEXT PRIMARY KEY, "n" BIGINT NOT NULL);
               CREATE INDEX "items_n_idx" ON {a_s}."items" ("n");
               INSERT INTO {a_s}."items" VALUES ('alpha', 1), ('beta', 2);"#
        ),
    );
    // Schema B: the hyphenated form. The same meta and data tables, plus the
    // identity table (one row, so the next identity value is 2) and a
    // partitioned table with one partition and one row.
    run(
        &mut c,
        &format!(
            r#"CREATE SCHEMA {b_s};
               CREATE TABLE {b_s}."_storagekit_meta" ("key" TEXT PRIMARY KEY, "value" TEXT NOT NULL);
               INSERT INTO {b_s}."_storagekit_meta" VALUES ('schema_version:persistence-kit', '1');
               CREATE TABLE {b_s}."items" ("label" TEXT PRIMARY KEY, "n" BIGINT NOT NULL);
               CREATE INDEX "items_n_idx" ON {b_s}."items" ("n");
               INSERT INTO {b_s}."items" VALUES ('gamma', 3), ('delta', 4);
               CREATE TABLE {b_s}."ds_items" ("__ds_pk" BIGINT GENERATED ALWAYS AS IDENTITY,
                 "label" TEXT COLLATE "C" NOT NULL, PRIMARY KEY ("__ds_pk"));
               INSERT INTO {b_s}."ds_items" ("label") VALUES ('first');
               CREATE TABLE {b_s}."parted" ("k" BIGINT NOT NULL, "v" TEXT, PRIMARY KEY ("k"))
                 PARTITION BY RANGE ("k");
               CREATE TABLE {b_s}."parted_p0" PARTITION OF {b_s}."parted" FOR VALUES FROM (0) TO (100);
               INSERT INTO {b_s}."parted" VALUES (5, 'five');"#
        ),
    );
    // `pk_foo` and `moot` must come through untouched.
    run(
        &mut c,
        "CREATE SCHEMA \"pk_foo\"; CREATE TABLE \"pk_foo\".\"keep\" (\"label\" TEXT PRIMARY KEY); \
         INSERT INTO \"pk_foo\".\"keep\" VALUES ('kept'); \
         CREATE SCHEMA \"moot\"; CREATE TABLE \"moot\".\"estate_rows\" (\"label\" TEXT PRIMARY KEY); \
         INSERT INTO \"moot\".\"estate_rows\" VALUES ('estate');",
    );

    // What the move must take, read from the server before the call.
    let before_a = relations_in(&mut c, a);
    let before_b = relations_in(&mut c, b);
    let kinds_b: std::collections::BTreeSet<&str> = before_b.iter().map(|(_, k)| k.as_str()).collect();
    for kind in ["r", "p", "i", "I", "S"] {
        assert!(kinds_b.contains(kind), "schema B holds a relation of kind {kind}: {before_b:?}");
    }

    let mut expected: Vec<ArchivedRelation> = Vec::new();
    let mut manifest_expected: Vec<String> = Vec::new();
    for (schema, relations) in [(a, &before_a), (b, &before_b)] {
        for (name, kind) in relations {
            let archived = archived_name(&mut c, schema, name);
            manifest_expected.push(format!("{schema}|{name}|{archived}|{kind}"));
            expected.push(ArchivedRelation {
                source_schema: schema.to_string(),
                source_name: name.clone(),
                archived_name: archived,
            });
        }
    }
    // Sorted by (source schema, source name) in byte order. The two schema
    // names are not in the order their hex digits suggest: the hyphen sorts
    // before the digits.
    expected.sort_by(|x, y| (&x.source_schema, &x.source_name).cmp(&(&y.source_schema, &y.source_name)));
    manifest_expected.sort();

    let got = archive(&db);

    assert_eq!(got, expected, "one entry per relation moved, sorted by (source schema, source name)");

    // The source schemas are emptied and still exist; pk_foo and moot are as they were.
    for schema in [a, b] {
        assert!(relations_in(&mut c, schema).is_empty(), "{schema} holds no relations after the move");
        assert!(schema_exists(&mut c, schema), "{schema} still exists");
    }
    assert_eq!(rows(&mut c, "SELECT \"label\" FROM \"pk_foo\".\"keep\""), ["kept"]);
    assert_eq!(rows(&mut c, "SELECT \"label\" FROM \"moot\".\"estate_rows\""), ["estate"]);

    // The archive holds exactly the moved relations, plus the manifest and its key index.
    let mut archive_names: Vec<String> = relations_in(&mut c, ARCHIVE_SCHEMA_NAME)
        .into_iter()
        .map(|(name, _)| name)
        .filter(|name| !name.starts_with(ARCHIVE_MANIFEST_TABLE_NAME))
        .collect();
    let mut moved_names: Vec<String> = got.iter().map(|r| r.archived_name.clone()).collect();
    archive_names.sort();
    moved_names.sort();
    assert_eq!(archive_names, moved_names, "nothing but the moved relations lands in moot_archive");

    // The manifest: one row per moved relation, with the source relkind.
    let mut manifest = manifest_rows(&mut c);
    manifest.sort();
    assert_eq!(manifest, manifest_expected, "manifest rows match the return value");
    let columns: Vec<String> = rows(
        &mut c,
        &format!(
            "SELECT column_name::text || ' ' || data_type::text || ' ' || \
             CASE WHEN is_nullable = 'YES' THEN 'YES' ELSE 'NO' END \
             FROM information_schema.columns \
             WHERE table_schema = {} AND table_name = {} ORDER BY column_name",
            quote_string_literal(ARCHIVE_SCHEMA_NAME),
            quote_string_literal(ARCHIVE_MANIFEST_TABLE_NAME),
        ),
    );
    assert_eq!(columns, MANIFEST_COLUMNS, "the manifest has the declared columns");
    let key: Vec<String> = rows(
        &mut c,
        &format!(
            "SELECT pg_get_constraintdef(k.oid) FROM pg_constraint k \
             JOIN pg_class r ON r.oid = k.conrelid JOIN pg_namespace n ON n.oid = r.relnamespace \
             WHERE n.nspname = {} AND r.relname = {} AND k.contype = 'p'",
            quote_string_literal(ARCHIVE_SCHEMA_NAME),
            quote_string_literal(ARCHIVE_MANIFEST_TABLE_NAME),
        ),
    );
    assert_eq!(key, ["PRIMARY KEY (archived_name)"], "the manifest is keyed by archived name");

    // Each relation reads back under its archived name.
    let archived = |schema: &str, name: &str| -> String {
        got.iter()
            .find(|r| r.source_schema == schema && r.source_name == name)
            .unwrap_or_else(|| panic!("{schema}.{name} was not archived"))
            .archived_name
            .clone()
    };
    assert_eq!(
        rows(&mut c, &format!("SELECT \"label\", \"n\"::text FROM {} ORDER BY \"label\"", in_archive(&archived(a, "items")))),
        ["alpha|1", "beta|2"],
    );
    assert_eq!(
        rows(&mut c, &format!("SELECT \"key\", \"value\" FROM {}", in_archive(&archived(a, "_storagekit_meta")))),
        ["schema_version:persistence-kit|1"],
    );
    assert_eq!(
        rows(&mut c, &format!("SELECT \"label\", \"n\"::text FROM {} ORDER BY \"label\"", in_archive(&archived(b, "items")))),
        ["delta|4", "gamma|3"],
    );
    assert_eq!(
        rows(&mut c, &format!("SELECT \"key\", \"value\" FROM {}", in_archive(&archived(b, "_storagekit_meta")))),
        ["schema_version:persistence-kit|1"],
    );

    // Indexes follow their table: the moved data table keeps its primary key and its secondary index.
    let items_b = archived(b, "items");
    assert_eq!(
        rows(
            &mut c,
            &format!(
                "SELECT count(*)::text FROM pg_index i JOIN pg_class t ON t.oid = i.indrelid \
                 JOIN pg_namespace n ON n.oid = t.relnamespace \
                 WHERE n.nspname = {} AND t.relname = {}",
                quote_string_literal(ARCHIVE_SCHEMA_NAME),
                quote_string_literal(&items_b),
            ),
        ),
        ["2"],
        "the primary key and the secondary index both moved with the table",
    );

    // The identity table: the sequence moved with its table, so an insert takes the next value.
    let ds_items = archived(b, "ds_items");
    let next: i64 = c
        .query_one(
            &format!("INSERT INTO {} (\"label\") VALUES ('second') RETURNING \"__ds_pk\"", in_archive(&ds_items)),
            &[],
        )
        .expect("insert into the identity table after the move")
        .get(0);
    assert_eq!(next, 2, "the identity sequence continues after the moved row");

    // The partitioned table: its partition moved too, so a row routed through the parent lands in it.
    let parted = archived(b, "parted");
    let part = archived(b, "parted_p0");
    run(&mut c, &format!("INSERT INTO {} (\"k\", \"v\") VALUES (6, 'six')", in_archive(&parted)));
    assert_eq!(
        rows(&mut c, &format!("SELECT \"k\"::text, \"v\" FROM {} ORDER BY \"k\"", in_archive(&parted))),
        ["5|five", "6|six"],
        "the moved parent reads its partition's rows",
    );
    assert_eq!(
        rows(&mut c, &format!("SELECT count(*)::text FROM {}", in_archive(&part))),
        ["2"],
        "the routed row landed in the moved partition",
    );
}

/// A second run finds nothing to move: it returns nothing, and the manifest
/// and the archived data are as the first run left them.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn archive_is_idempotent() {
    let Some(db) = TestDatabase::from_env("archive_is_idempotent") else {
        return;
    };
    let mut c = raw(&db);
    create_items(&mut c, OLD_FORM_SIMPLE, &["alpha", "beta"]);

    let first = archive(&db);
    assert!(!first.is_empty(), "the first run moves the schema's relations");
    let manifest_before = manifest_rows(&mut c);
    let items = archived_name(&mut c, OLD_FORM_SIMPLE, "items");

    let second = archive(&db);

    assert!(second.is_empty(), "a second run moves nothing: {second:?}");
    assert_eq!(manifest_rows(&mut c), manifest_before, "the manifest is unchanged");
    assert_eq!(
        rows(&mut c, &format!("SELECT \"label\" FROM {} ORDER BY \"label\"", in_archive(&items))),
        ["alpha", "beta"],
        "the archived rows are still there",
    );
}
