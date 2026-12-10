//! Archive of estate-ID schemas on PostgreSQL.
//!
//! An estate database can carry `pk_<estate id>` schemas left by an earlier
//! backend. `PostgresStorage::archive_estate_id_schemas` moves every relation
//! in each such schema into `moot_archive`, under a name derived from where
//! the relation came from, and records each move in
//! `moot_archive._moot_archive_manifest`. Moved relations keep their rows,
//! indexes, identity sequences and partitions. Nothing is dropped; the source
//! schemas stay in place, empty of relations.
//!
//! The move runs under the estate-open session lock, in one transaction, on
//! one pooled connection. A relation's base archived name is `a_` followed by
//! the MD5 of `schema.name`, so the same relation gets the same base name on
//! every run. When the base name is already a relation or a type name in the
//! archive or in the source schema, or the `_` + base array type name is, the
//! next free `_2`, `_3`, ... is used. Relations are addressed by (schema, name)
//! throughout; a rename changes only the renamed relation's own name.


mod archive_estate_id_schemas;
mod archive_sql_helpers;
mod archived_relation;
mod is_estate_id_schema_name;
mod move_estate_id_schemas;
mod relation;

pub use archived_relation::ArchivedRelation;
pub(crate) use is_estate_id_schema_name::is_estate_id_schema_name;

/// The manifest table in `moot_archive`: one row per relation the archive
/// moved, keyed by the archived name the relation now has.
pub const ARCHIVE_MANIFEST_TABLE_NAME: &str = "_moot_archive_manifest";
