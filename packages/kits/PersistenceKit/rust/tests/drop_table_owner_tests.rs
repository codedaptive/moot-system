//! K-641 and K-642 on the SQLite backend, read through the public API.
//!
//! K-641 (DropTable across kits): a DropTable in one kit's ladder ends the
//! registered declaration and the owner entry of a table only when the migrating
//! kit owns that table. Another kit's table keeps its declared layout, so a
//! whole-row read decodes its uuid column as a uuid. Three cases:
//!
//! - per hop: the dropping kit's committed 1 -> 2 hop drops the table, then
//!   recreates it and seeds one row with raw DDL; its 2 -> 3 hop fails;
//! - final site: the owning kit seeds one row, then the dropping kit reopens at
//!   its stored version with a historical DropTable in its declaration, so no
//!   hop runs and only the end-of-apply prune can act;
//! - own kit: the owning kit's DropTable unregisters its own table and leaves
//!   no physical table behind.
//!
//! K-642 (drop and recreate): a ladder whose 1 -> 2 hop drops a table, creates
//! it again and seeds one row, with the same table in its target declaration.
//! After the migrate succeeds, the table stays registered under its kit and the
//! seeded row reads typed. The control case adds a failing 2 -> 3 hop. Its
//! committed view already keeps the table, so it is a control and makes no red
//! claim.
//!
//! K-674 (replay): `SqliteStorage::replay_ladder` runs one ladder from a version
//! without touching the ledger. After a successful replay, the owning kit's
//! dropped table is pruned from the registry, another kit's table keeps its
//! layout, and a re-declared table stays typed. A failed replay leaves the row,
//! the table and its layout as they were, at top level and inside a bracket that
//! catches the failure. A successful replay inside a bracket that rolls back
//! leaves the row and its typed read as they were.
//!
//! The owner map and the registered declarations are crate-private. Their state
//! checks are in `src/sqlite/drop_owner_tests/` (`migrate_drop.rs`,
//! `replay_drop.rs`), children of the `sqlite` module, over the same ladders. The rollback restoration of the same state is
//! in `sqlite::s50_rollback_declarations`, and these tests do not share cases
//! with that twin.

use persistence_kit::{
    ColumnDeclaration, IsolationLevel, Migration,
    SchemaDeclaration, SchemaOperation, Storage, StorageError, TableDeclaration,
    TypedValue,
};
use std::collections::BTreeMap;
use uuid::Uuid;

use crate::common::uncached_sqlite_storage;

mod support;
mod ladder_support;
mod migrate_drop;
mod replay_drop;

use support::*;
use ladder_support::*;
