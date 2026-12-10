//! Catalog probes for the archive suite: rows, schemas, relations and the manifest.

use persistence_kit::sql_quoting::{quote_identifier, quote_string_literal};
use persistence_kit::{ARCHIVE_MANIFEST_TABLE_NAME, ARCHIVE_SCHEMA_NAME};
use super::support::*;

/// Each row of `sql`'s result as its columns' text joined by `|`, in the
/// order the query returns them. Every selected column must be cast to text
/// in the SQL; queries that compare sets sort in Rust.
pub(super) fn rows(c: &mut postgres::Client, sql: &str) -> Vec<String> {
    c.query(sql, &[])
        .unwrap_or_else(|e| panic!("{sql}: {e}"))
        .iter()
        .map(|row| (0..row.len()).map(|i| row.get::<_, String>(i)).collect::<Vec<_>>().join("|"))
        .collect()
}

/// Whether the schema exists.
pub(super) fn schema_exists(c: &mut postgres::Client, schema: &str) -> bool {
    c.query_one(
        "SELECT EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = $1)",
        &[&schema],
    )
    .expect("pg_namespace")
    .get(0)
}

/// Whether the relation `schema.name` exists.
pub(super) fn relation_exists(c: &mut postgres::Client, schema: &str, name: &str) -> bool {
    c.query_one(
        "SELECT EXISTS (SELECT 1 FROM pg_class r JOIN pg_namespace n ON n.oid = r.relnamespace \
         WHERE n.nspname = $1 AND r.relname = $2)",
        &[&schema, &name],
    )
    .expect("pg_class")
    .get(0)
}

/// Every relation the archive moves in `schema`, as (name, relkind), sorted by
/// name: tables, partitioned tables, views, materialized views, sequences,
/// foreign tables, indexes and partitioned indexes. Read from the server, so
/// the expected move set comes from the database rather than from this suite.
pub(super) fn relations_in(c: &mut postgres::Client, schema: &str) -> Vec<(String, String)> {
    let mut out: Vec<(String, String)> = c
        .query(
            "SELECT r.relname::text, r.relkind::text FROM pg_class r \
             JOIN pg_namespace n ON n.oid = r.relnamespace \
             WHERE n.nspname = $1 AND r.relkind::text IN ('r','p','v','m','S','f','i','I')",
            &[&schema],
        )
        .expect("pg_class")
        .iter()
        .map(|row| (row.get(0), row.get(1)))
        .collect();
    out.sort();
    out
}

/// The archived name the contract gives `schema.name`: `a_` + md5 of the
/// dotted name, as the server computes it.
pub(super) fn archived_name(c: &mut postgres::Client, schema: &str, name: &str) -> String {
    let dotted = format!("{schema}.{name}");
    c.query_one("SELECT 'a_' || md5($1)", &[&dotted]).expect("md5").get(0)
}

/// The manifest's rows, each as `source_schema|source_name|archived_name|relkind`,
/// in archived-name order.
pub(super) fn manifest_rows(c: &mut postgres::Client) -> Vec<String> {
    rows(
        c,
        &format!(
            "SELECT \"source_schema\", \"source_name\", \"archived_name\", \"relkind\" FROM {}.{} \
             ORDER BY \"archived_name\" COLLATE \"C\"",
            quote_identifier(ARCHIVE_SCHEMA_NAME),
            quote_identifier(ARCHIVE_MANIFEST_TABLE_NAME),
        ),
    )
}

/// `name` as a quoted identifier inside `moot_archive`.
pub(super) fn in_archive(name: &str) -> String {
    format!("{}.{}", quote_identifier(ARCHIVE_SCHEMA_NAME), quote_identifier(name))
}

/// Creates `schema` with an `items` table (`label` TEXT PRIMARY KEY, `n`
/// BIGINT) holding `labels` as rows, `n` counting from 1.
pub(super) fn create_items(c: &mut postgres::Client, schema: &str, labels: &[&str]) {
    let s = quote_identifier(schema);
    run(c, &format!("CREATE SCHEMA {s}"));
    run(c, &format!("CREATE TABLE {s}.\"items\" (\"label\" TEXT PRIMARY KEY, \"n\" BIGINT NOT NULL)"));
    for (i, label) in labels.iter().enumerate() {
        run(
            c,
            &format!(
                "INSERT INTO {s}.\"items\" (\"label\", \"n\") VALUES ({}, {})",
                quote_string_literal(label),
                i + 1
            ),
        );
    }
}
