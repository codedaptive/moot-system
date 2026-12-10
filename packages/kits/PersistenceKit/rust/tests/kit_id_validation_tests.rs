//! Kit-ID validation (S-115) on every registration and rename path, and the
//! ordering that keeps the SQL identifier walk first.
//!
//! A kit ID is non-empty printable ASCII: bytes 0x21 through 0x7E. Each path
//! that registers a kit (`open`, `open_existing`, `migrate`, and SQLite's
//! `replay_ladder`) and both inputs of `rename_schema_kit` refuse any other ID
//! with `ConstraintViolation`. The refusal comes before the ledger is read or
//! written, before any DDL, and before any row or notification changes, so it
//! holds on an empty estate and when both rename IDs are equal.
//!
//! The SQL identifier walk runs first: a declaration whose table name is
//! outside the identifier rule is refused with `InvalidIdentifier` naming that
//! table, whatever its kit ID.
//!
//! The estate is read through the public API only: `schema_ledger_version_for`,
//! `table_exists`, `has_no_tables` and `RowStore::query`. Notifications are
//! checked with a non-blocking `try_recv` after each populated registration or
//! rename scenario; a closing live write proves that scenario's feed works.
//!
//! PostgreSQL cases run only when `PERSISTENCEKIT_PG_URL` names a scratch server
//! (`common`); without it they skip, and a skip is not live evidence.

use crate::common;

use std::collections::{BTreeMap, BTreeSet};
use std::sync::mpsc::{Receiver, TryRecvError};
use std::time::Duration;

use common::{uncached_sqlite_storage, TestDatabase};
use persistence_kit::inmemory::InMemoryStorage;
use persistence_kit::schema::{
    ColumnDeclaration, Migration, SchemaDeclaration, SchemaOperation, TableDeclaration,
};
use persistence_kit::{
    BackendConfiguration, EstateCacheConfig, EstateConfiguration, PostgresStorage,
    SchemaKitRenameOutcome, SchemaLedgerVersion, Storage, StorageError, StorageEvent,
    StorageResult, TableChange, TypedValue,
};
use uuid::Uuid;

mod support;
mod oracle_support;
mod scenario_support;
mod validator;
mod sqlite;
mod in_memory;
mod postgres_live;

use support::*;
use oracle_support::*;
use scenario_support::*;
