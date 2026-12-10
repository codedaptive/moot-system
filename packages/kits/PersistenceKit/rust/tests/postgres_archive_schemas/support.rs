//! Shared setup for the archive suite: the name vectors, the stores and the archive call.

use persistence_kit::{ArchivedRelation, BackendConfiguration, EstateConfiguration, PostgresStorage};
use uuid::Uuid;

/// The lower-case simple form of an old estate-ID schema name.
pub(super) const OLD_FORM_SIMPLE: &str = "pk_0123456789abcdef0123456789abcdef";
/// The upper-case hyphenated form of an old estate-ID schema name.
pub(super) const OLD_FORM_HYPHENATED: &str = "pk_01234567-89AB-CDEF-0123-456789ABCDEF";

/// Names the predicate must accept. The mixed-case vectors cover letter case
/// within each form; the `pk_` prefix is lower-case in both.
pub(super) const ACCEPTED: [&str; 2] = [
    "pk_0123456789abcdef0123456789ABCDEF",
    "pk_01234567-89ab-cdef-0123-456789ABCDEF",
];

/// Names the predicate must leave alone, each with the reason it is not an
/// estate-ID schema. Every one holds a table, so a wrongly moved name shows.
pub(super) const REJECTED: [&str; 7] = [
    // No hex at all.
    "pk_foo",
    // 31 hex digits: one short of the simple form.
    "pk_0123456789abcdef0123456789abcde",
    // 33 hex digits: one over the simple form.
    "pk_0123456789abcdef0123456789abcdef0",
    // The prefix is case-sensitive.
    "PK_0123456789abcdef0123456789abcdef",
    // The estate schema itself.
    "moot",
    // The archive schema itself.
    "moot_archive",
    // 'g' is not a hex digit.
    "pk_01234567-89ab-cdef-0123-456789abcdeg",
];

/// The manifest's columns, as `name type nullability`, in name order.
pub(super) const MANIFEST_COLUMNS: [&str; 4] = [
    "archived_name text NO",
    "relkind text NO",
    "source_name text NO",
    "source_schema text NO",
];

pub(super) fn storage(url: &str) -> PostgresStorage {
    PostgresStorage::new(EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Postgresql {
            connection_string: url.to_string(),
            pool_size: 1,
            connection_timeout_secs: 5.0,
            idle_timeout_secs: 30.0,
        },
    ))
    .expect("construct postgres storage")
}

pub(super) fn raw(url: &str) -> postgres::Client {
    postgres::Client::connect(url, postgres::NoTls).expect("raw client")
}

/// The archive entry point, run on a storage that was never opened: the
/// archive needs no open or migrate first.
pub(super) fn archive(url: &str) -> Vec<ArchivedRelation> {
    storage(url).archive_estate_id_schemas().expect("archive_estate_id_schemas")
}

/// Runs DDL or DML on the server, panicking with the statement on failure.
pub(super) fn run(c: &mut postgres::Client, sql: &str) {
    c.batch_execute(sql).unwrap_or_else(|e| panic!("{sql}: {e}"));
}
