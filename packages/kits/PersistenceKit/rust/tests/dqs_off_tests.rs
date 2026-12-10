//! Double-quoted string literals are off on every production SQLite open
//! (K-535, S-44). SQLite's DQS fallback reads an unresolved `"name"` as a
//! string literal, so a read naming a column the physical table lacks returns
//! the column's own name as its value. With DQS off the same read fails with
//! `no such column`, which the kit maps to `StorageError::BackendError`.
//!
//! The production connections are private, so these tests observe DQS through
//! behaviour: a probe name that only the string-literal fallback could accept.

use crate::common;

use std::collections::BTreeMap;

use persistence_kit::{
    BackendConfiguration, Column, ColumnDeclaration, EstateConfiguration, EstateEncryptionConfig,
    InventorySnapshotError, InventorySnapshotLimits, Migration, SchemaDeclaration, SchemaOperation,
    SqliteShard, SqliteStorage, Storage,
    StorageError, StoragePredicate, TableDeclaration, TypedValue,
};
use uuid::Uuid;

use common::ScratchDir;

mod support;
mod s152_support;
mod mapping_support;
mod open_dqs;
mod stale_columns;
mod s152_premise;

use support::*;
use s152_support::*;
use mapping_support::*;
