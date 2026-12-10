//! The PostgreSQL archive of estate-ID schemas (`archive_estate_id_schemas`).
//!
//! Before one estate per database, each estate had its own `pk_<estate id>`
//! schema. Those debris schemas are not read by the estate schema any more.
//! The archive moves every relation of each such schema into `moot_archive`
//! under a collision-free name, records the mapping in
//! `_moot_archive_manifest`, and drops nothing.
//!
//! - Only names of the form `pk_` + 32 hex digits, or `pk_` + the 8-4-4-4-12
//!   hyphenated form, are estate-ID schemas. Every other name is left alone.
//! - The two old forms are the lower-case simple form (Rust's
//!   `format!("pk_{}", estate_id.simple())`) and the upper-case hyphenated
//!   form (Swift's `"pk_" + estateID.uuidString`).
//! - Archived names are `a_` + md5 of `schema.name`, computed by the server,
//!   so both ports agree byte for byte. A name taken in `moot_archive` or in
//!   the source schema gets `_2`, then `_3`, and so on.
//!
//! Live cases run only when PERSISTENCEKIT_PG_URL names a scratch server; each
//! makes its own database. The expected archived names are asked of the server
//! (`md5` in SQL), not reimplemented here.

mod support;
mod support_catalog;

mod moves;
mod predicate;
mod reruns;
mod suffixes;
