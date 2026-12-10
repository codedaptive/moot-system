//! Schema evolution evicts the storage's own row-store cache.
//!
//! A schema change that rewrites rows (DROP COLUMN) emits no `TableChange`, so
//! the invalidator never sees it. The storage evicts its own hot tier when the
//! change runs: at `migrate`, at `open` with a newer declaration, and at SQLite
//! `replay_ladder`, on success and on failure. Each test warms a row, runs the
//! change, and reads the row back. A cached row still carries the dropped
//! `note` column, so the read fails when the eviction is missing.
//!
//! Cache-eviction tests assert warmth before each change with `is_cached`. A row
//! that was never cached would prove nothing. Separate uncached regressions prime
//! prepared statements to check their result metadata after a schema change.
//! Two more regressions read the declaration a migrate or a SQLite `replay_ladder`
//! leaves behind: the inventory snapshot's column list, and the typed decode of a
//! column that a same-kit migrate or a replayed ADD COLUMN adds. Both must see the
//! migrated declaration, not the v1 one.
//!
//! No sleeps and no polls. The seed write emits a `TableChange` that the runner
//! applies on its own thread. `close()` stops that runner and joins it, so the
//! seed's eviction cannot land after the warm read. Both backends stay usable
//! after `close()`, which only stops the runner.

use crate::cache_config::EstateCacheConfig;
use crate::cache_invalidator::InvalidatorProbe;
use crate::caching_row_store::CachingRowStore;
use crate::inmemory::InMemoryStorage;
use crate::inventory_snapshot::InventorySnapshotLimits;
use crate::predicate::StoragePredicate;
use crate::row_store::RowStore;
use crate::schema::{ColumnDeclaration, Migration, SchemaDeclaration, SchemaOperation, TableDeclaration};
use crate::sqlite::SqliteStorage;
use crate::storage::{BackendConfiguration, EstateConfiguration, Storage};
use crate::test_scratch::ScratchDir;
use crate::types::{Column, StorageRow, TypedValue};
use crate::StorageEvent;
use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;
use uuid::Uuid;

mod estate_fixtures;
mod row_assertions;
mod schema_fixtures;
use estate_fixtures::*;
use row_assertions::*;
use schema_fixtures::*;

mod migrate_drop_column;
mod migrate_ladder;
mod open_and_replay_ladder;
