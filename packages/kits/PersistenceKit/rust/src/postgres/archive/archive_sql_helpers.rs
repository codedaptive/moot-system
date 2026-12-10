//! The archive's SQL helpers: the free-name check, the `ALTER` keyword and the error form.

use postgres::Client;

use crate::postgres::{pg_err_text, ARCHIVE_SCHEMA_NAME};
use crate::{StorageError, StorageResult};

/// Whether `candidate` is already held in the archive or in `source`, by a
/// relation or by a type, or its array type name is. The type checks matter
/// because a table or view brings two types with it: a row type named like the
/// relation, and an array type named `_` + the relation's name. Moving the
/// relation under a name that a type holds, or whose `_` array name a type
/// holds, would fail on one of those types, and the archive would fail on
/// every retry. A domain, for example, is a type but not a relation. Both type
/// names are read in one query: `$3` and `'_' || $3`.
pub(super) fn name_taken(client: &mut Client, source: &str, candidate: &str) -> StorageResult<bool> {
    client
        .query_one(
            "SELECT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace \
                            WHERE n.nspname::text IN ($1, $2) AND c.relname::text = $3) \
                 OR EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace \
                            WHERE n.nspname::text IN ($1, $2) AND t.typname::text IN ($3, '_' || $3))",
            &[&ARCHIVE_SCHEMA_NAME, &source, &candidate],
        )
        .map(|row| row.get(0))
        .map_err(|e| archive_err("name check", &e))
}

/// The `ALTER` object keyword for a relation kind. The kinds come from the
/// catalog query, which selects only these eight, so any other value is a
/// catalog this code does not understand and is reported, not guessed at.
pub(super) fn alter_keyword(kind: &str) -> StorageResult<&'static str> {
    match kind {
        "r" | "p" => Ok("TABLE"),
        "f" => Ok("FOREIGN TABLE"),
        "v" => Ok("VIEW"),
        "m" => Ok("MATERIALIZED VIEW"),
        "S" => Ok("SEQUENCE"),
        "i" | "I" => Ok("INDEX"),
        other => Err(StorageError::BackendError {
            underlying: format!("archive: unexpected relkind {other}"),
        }),
    }
}

/// A failed archive step as the backend error the archive reports. The
/// `archive:` prefix tells it apart from an open or migrate failure.
pub(super) fn archive_err(step: &str, e: &postgres::Error) -> StorageError {
    StorageError::BackendError {
        underlying: format!("archive: {step}: {}", pg_err_text(e)),
    }
}
