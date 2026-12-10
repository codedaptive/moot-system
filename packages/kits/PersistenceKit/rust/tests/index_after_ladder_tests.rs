//! Declared indices are created after the migration ladder has run, on every
//! successful open: the first open at a new version, and every reopen at the
//! current version.
//!
//! The fixture reproduces CorpusKit's `index_state_store` shape locally, so
//! PersistenceKit's tests do not depend on CorpusKit: a v2 whose 1->2 hop adds
//! `operational_bitmap`, and a partial index that names that column.
//!
//! SQLite ordering is observed through a probe as well as a successful open.
//! With double-quoted strings off, creating an index over a not-yet-added
//! column fails. The 1->2 hop carries a SQLite-only statement that copies
//! whether the index is listed in `sqlite_master` into a table, proving that
//! declared indices are still absent while the hop runs.
//!
//! The PostgreSQL gates in this module run only when PERSISTENCEKIT_PG_URL names a
//! scratch server; each makes its own database (see `common`).

use crate::common;

use common::{ScratchDir, TestDatabase};
use persistence_kit::schema::{
    ColumnDeclaration, IndexDeclaration, Migration, SchemaDeclaration, SchemaOperation, TableDeclaration,
};
use persistence_kit::sqlite::SqliteStorage;
use persistence_kit::storage::{BackendConfiguration, EstateConfiguration};
use persistence_kit::types::{Column, TypedValue};
use persistence_kit::{PostgresStorage, Storage, StoragePredicate};
use rusqlite::OptionalExtension;
use std::collections::BTreeMap;
use uuid::Uuid;

mod support;
mod pg_support;
mod sqlite;
mod postgres_live;

use support::*;
use pg_support::*;
