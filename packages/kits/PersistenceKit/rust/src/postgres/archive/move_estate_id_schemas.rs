//! `move_estate_id_schemas`: the naming, move and manifest passes inside the archive transaction.

use postgres::Client;

use super::archive_sql_helpers::{alter_keyword, archive_err, name_taken};
use super::relation::Relation;
use super::{is_estate_id_schema_name, ArchivedRelation, ARCHIVE_MANIFEST_TABLE_NAME};
use crate::postgres::ARCHIVE_SCHEMA_NAME;
use crate::sql_quoting::quote_identifier;
use crate::StorageResult;

/// The move itself, inside the transaction `archive_in_transaction` opened.
pub(super) fn move_estate_id_schemas(client: &mut Client) -> StorageResult<Vec<ArchivedRelation>> {
    let schema_names: Vec<String> = client
        .query("SELECT nspname::text FROM pg_namespace", &[])
        .map_err(|e| archive_err("list schemas", &e))?
        .iter()
        .map(|row| row.get::<_, String>(0))
        .filter(|name| is_estate_id_schema_name(name))
        .collect();
    if schema_names.is_empty() {
        return Ok(Vec::new());
    }

    // Every relation kind a move can take, read with its owned-sequence flag.
    // The sort compares the names' UTF-8 bytes (Rust's String order), the byte
    // order the contract fixes for both ports, so the result does not depend on
    // locale collation.
    let mut relations: Vec<Relation> = client
        .query(
            "SELECT n.nspname::text, c.relname::text, c.relkind::text, \
                    EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_class'::regclass \
                            AND d.objid = c.oid AND d.deptype IN ('a', 'i')) \
             FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace \
             WHERE n.nspname::text = ANY($1) \
               AND c.relkind::text IN ('r', 'p', 'v', 'm', 'S', 'f', 'i', 'I')",
            &[&schema_names],
        )
        .map_err(|e| archive_err("list relations", &e))?
        .iter()
        .map(|row| Relation {
            schema: row.get(0),
            name: row.get(1),
            kind: row.get(2),
            owned: row.get(3),
            archived_name: String::new(),
        })
        .collect();
    if relations.is_empty() {
        return Ok(Vec::new());
    }
    relations.sort_by(|a, b| (&a.schema, &a.name).cmp(&(&b.schema, &b.name)));

    // The archive and its manifest are created only once there is something to
    // move, so a database with no estate-ID schema gains no `moot_archive`.
    client
        .batch_execute(&format!("CREATE SCHEMA IF NOT EXISTS {}", quote_identifier(ARCHIVE_SCHEMA_NAME)))
        .map_err(|e| archive_err("create archive", &e))?;
    client
        .batch_execute(&format!(
            "CREATE TABLE IF NOT EXISTS {}.{} (\"archived_name\" TEXT PRIMARY KEY, \
             \"source_schema\" TEXT NOT NULL, \"source_name\" TEXT NOT NULL, \"relkind\" TEXT NOT NULL)",
            quote_identifier(ARCHIVE_SCHEMA_NAME),
            quote_identifier(ARCHIVE_MANIFEST_TABLE_NAME),
        ))
        .map_err(|e| archive_err("create manifest", &e))?;

    // Naming pass. Each relation is renamed in its source schema before the
    // move, so the free-name check sees the source schema's own names. The
    // rename also renames a table's row type and a constraint's index.
    for rel in &mut relations {
        let dotted = format!("{}.{}", rel.schema, rel.name);
        let base: String = client
            .query_one("SELECT 'a_' || md5($1)", &[&dotted])
            .map_err(|e| archive_err("base name", &e))?
            .get(0);
        let mut candidate = base.clone();
        let mut suffix = 2;
        while name_taken(client, &rel.schema, &candidate)? {
            candidate = format!("{base}_{suffix}");
            suffix += 1;
        }
        client
            .batch_execute(&format!(
                "ALTER {} {}.{} RENAME TO {}",
                alter_keyword(&rel.kind)?,
                quote_identifier(&rel.schema),
                quote_identifier(&rel.name),
                quote_identifier(&candidate),
            ))
            .map_err(|e| archive_err("rename", &e))?;
        rel.archived_name = candidate;
    }

    // Move pass. Indexes and owned sequences move with their table, and
    // ALTER SEQUENCE ... SET SCHEMA on an owned sequence is an error, so they
    // are skipped here. A partition moves on its own SET SCHEMA, because a
    // partitioned parent's SET SCHEMA does not carry its partitions.
    for rel in &relations {
        let moves_with_table = matches!(rel.kind.as_str(), "i" | "I") || (rel.kind == "S" && rel.owned);
        if moves_with_table {
            continue;
        }
        client
            .batch_execute(&format!(
                "ALTER {} {}.{} SET SCHEMA {}",
                alter_keyword(&rel.kind)?,
                quote_identifier(&rel.schema),
                quote_identifier(&rel.archived_name),
                quote_identifier(ARCHIVE_SCHEMA_NAME),
            ))
            .map_err(|e| archive_err("move", &e))?;
    }

    // Manifest pass: one row per relation, indexes and sequences included.
    for rel in &relations {
        client
            .execute(
                &format!(
                    "INSERT INTO {}.{} (\"archived_name\", \"source_schema\", \"source_name\", \"relkind\") \
                     VALUES ($1, $2, $3, $4)",
                    quote_identifier(ARCHIVE_SCHEMA_NAME),
                    quote_identifier(ARCHIVE_MANIFEST_TABLE_NAME),
                ),
                &[&rel.archived_name, &rel.schema, &rel.name, &rel.kind],
            )
            .map_err(|e| archive_err("manifest", &e))?;
    }

    Ok(relations
        .into_iter()
        .map(|rel| ArchivedRelation {
            source_schema: rel.schema,
            source_name: rel.name,
            archived_name: rel.archived_name,
        })
        .collect())
}
