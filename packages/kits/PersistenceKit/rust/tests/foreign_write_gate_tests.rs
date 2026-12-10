//! A write from another thread never joins an open transaction bracket.
//! While thread A's bracket is open, thread B's row,
//! audit and blob writes through the shared storage wait for A to commit or
//! roll back and then run on their own, in arrival order. A's own thread still
//! writes inside A's bracket through any handle on the same storage.
//!
//! Cross-backend cases use SQLite (one connection) and InMemory (one
//! `Mutex<State>` whose rollback restores a whole-state snapshot).
//! Gate-queue checks require `test-support` to observe the foreign operation
//! waiting before sampling its completion.

#[cfg(feature = "test-support")]
use persistence_kit::AuditEvent;
use persistence_kit::inmemory::InMemoryStorage;
use persistence_kit::{
    BackendConfiguration, Column, ColumnDeclaration, EstateConfiguration,
    IsolationLevel, SchemaDeclaration, SqliteStorage, Storage, StorageError, StoragePredicate,
    TableDeclaration, TypedValue,
};
use std::collections::BTreeMap;
#[cfg(feature = "test-support")]
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc;
use std::sync::Arc;
use std::thread;
use std::time::Duration;
#[cfg(feature = "test-support")]
use std::time::Instant;
#[cfg(feature = "test-support")]
use substrate_types::hlc::HLC;
use uuid::Uuid;

use crate::common;

use common::ScratchDir;

mod support;
#[cfg(feature = "test-support")]
mod gate_support;
mod hop_support;
#[cfg(feature = "test-support")]
mod foreign_writes;
mod owner_brackets;
#[cfg(feature = "test-support")]
mod foreign_ddl;
mod migration_nesting;

use support::*;
#[cfg(feature = "test-support")]
use gate_support::*;
use hop_support::*;
