//! `impl Storage for InMemoryStorage`, kept whole: one trait impl, which Rust requires in one block.

use super::InMemoryStorage;
use crate::audit_log::AuditLog;
use crate::blob_store::BlobStore;
use crate::error::{StorageError, StorageResult};
use crate::inmemory::apply_migrations_inner::apply_migrations_inner;
use crate::inmemory::in_memory_audit_log::InMemoryAuditLog;
use crate::inmemory::in_memory_blob_store::InMemoryBlobStore;
use crate::inmemory::in_memory_observer::InMemoryObserver;
use crate::inmemory::register_declared_indexes::register_declared_indexes;
use crate::inmemory::state::State;
use crate::inventory_snapshot::{
    InventorySnapshot, InventorySnapshotBuilder, InventorySnapshotLimits, InventorySnapshotResult,
    INVENTORY_SNAPSHOT_DRAWERS_TABLE, INVENTORY_SNAPSHOT_NODES_TABLE,
};
use crate::observer::StorageObserver;
use crate::row_store::RowStore;
use crate::schema::{validate_kit_id, SchemaDeclaration};
use crate::storage::{
    EstateConfiguration, IsolationLevel, SchemaKitRenameOutcome, SchemaLedgerVersion, Storage,
    StorageTransaction,
};
use crate::tx_coordinator::TxCoordinator;
use std::sync::{Arc, Mutex};

impl Storage for InMemoryStorage {
    /// The in-memory backend has no page model and no on-disk footprint:
    /// nothing is ever reclaimable (explicit per-backend contract).
    fn estimated_reclaimable_bytes(
        &self,
    ) -> Result<i64, crate::maintenance::MaintenanceError> {
        Ok(0)
    }

    /// Explicit no-op (per the maintenance backend table). The report says
    /// `performed: false` so callers can distinguish "ran and freed
    /// nothing" from "nothing to run".
    fn perform_maintenance(
        &self,
        _progress: Option<&(dyn Fn(crate::maintenance::MaintenanceProgress) + Send + Sync)>,
        _should_cancel: Option<&(dyn Fn() -> bool + Send + Sync)>,
    ) -> Result<crate::maintenance::MaintenanceReport, crate::maintenance::MaintenanceError>
    {
        Ok(crate::maintenance::MaintenanceReport::no_op(
            "inmemory",
            "in-memory backend holds no pages; nothing to reclaim",
        ))
    }

    fn configuration(&self) -> &EstateConfiguration {
        &self.configuration
    }

    fn row_store(&self) -> Arc<dyn RowStore> {
        match &self.cache {
            Some(cache) => cache.clone(),
            None => self.base_row_store(),
        }
    }

    fn blob_store(&self) -> Arc<dyn BlobStore> {
        Arc::new(InMemoryBlobStore {
            state: self.state.clone(),
            blob_hub: self.blob_hub.clone(),
            tx_coord: self.tx_coord.clone(),
        })
    }

    fn audit_log(&self) -> Arc<dyn AuditLog> {
        Arc::new(InMemoryAuditLog {
            state: self.state.clone(),
            tx_coord: self.tx_coord.clone(),
        })
    }

    fn observer(&self) -> Arc<dyn StorageObserver> {
        Arc::new(InMemoryObserver {
            hub: self.hub.clone(),
            blob_hub: self.blob_hub.clone(),
        })
    }

    fn capture_inventory_snapshot(
        &self,
        limits: InventorySnapshotLimits,
    ) -> InventorySnapshotResult<InventorySnapshot> {
        // One lock covers both count checks and copies. Do not route through
        // RowStore::query: that API builds an unbounded Vec before this
        // primitive can apply its limits.
        let state = self.state.lock().unwrap();
        let drawers = state
            .tables
            .get(INVENTORY_SNAPSHOT_DRAWERS_TABLE)
            .ok_or_else(|| StorageError::InvalidQuery {
                detail: "inventory snapshot: drawers table not found".to_owned(),
            })?;
        let nodes = state
            .tables
            .get(INVENTORY_SNAPSHOT_NODES_TABLE)
            .ok_or_else(|| StorageError::InvalidQuery {
                detail: "inventory snapshot: nodes table not found".to_owned(),
            })?;
        let mut snapshot = InventorySnapshotBuilder::new(limits, drawers.rows.len(), nodes.rows.len())?;
        for row in drawers.rows.values() {
            // Account while still borrowing the stored row, before cloning any
            // body into the retained snapshot.
            snapshot.copy_drawer_values(row)?;
        }
        for row in nodes.rows.values() {
            snapshot.copy_node_values(row)?;
        }
        Ok(snapshot.finish())
    }

    /// Dataset store override: returns the storage's single shared
    /// `InMemoryDatasetStore` instance — every call sees the same dataset
    /// state.
    /// Note: InMemory dataset state is separate from `InMemoryStorage.state`
    /// (it does not participate in `transaction()` rollbacks). This is
    /// acceptable for a test double — individual operation correctness is
    /// what the dataset conformance tests verify.
    fn dataset_store(&self) -> StorageResult<Arc<dyn crate::dataset_store::DatasetStore>> {
        Ok(self.dataset_store.clone())
    }

    // Schema DDL (open, rename_schema_kit, migrate) is a write: transaction
    // rollback restores the whole state snapshot, schema included. Calls from
    // another thread take a `WriteTurn` and wait for an open transaction.
    // Inside `apply_migrations_inner` a ladder hole is refused before any state
    // changes, and a failed hop restores the state from entry (first hop) or
    // from that hop's start (later hop), whether or not the caller commits.
    /// Apply the schema, evicting this storage's present-read cache at scope end
    /// on success or failure. Emits no `TableChange`; a first open's cache is empty.
    fn open(&self, schema: &SchemaDeclaration) -> StorageResult<()> {
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        // Validate SQL names, then the kit ID, before the write turn or any
        // state change. The migration runner refuses a ladder hole before it
        // changes any state, and restores state on a failed hop even when the
        // caller catches the error.
        schema.validate_table_names()?;
        let _turn = self.tx_coord.write_turn();
        let mut state = self.state.lock().unwrap();
        // Validation passed: the ledger now exists, as the SQL backends' ledger
        // DDL runs here, even when no migration follows (current version, or
        // a version-0 schema that records no row).
        state.ledger_mut();
        // Gate on per-kit version so a second kit opening on this storage
        // does not skip migration because another kit advanced the global
        // schema_version counter above this kit's target version.
        let kit_current = state.kit_version(&schema.kit_id);
        if kit_current < schema.version {
            apply_migrations_inner(&mut state, schema)?;
        }
        // After the ladder, and also when it is skipped at the current
        // version: an index declared after its table was created is
        // registered on this open. A failed ladder returned above, so a
        // failed call registers nothing.
        register_declared_indexes(&mut state, &schema.indices);
        Ok(())
    }

    fn close(&self) -> StorageResult<()> {
        if let Some(runner) = &self.invalidator { runner.stop(); }
        Ok(())
    }

    fn current_schema_version(&self) -> StorageResult<i32> {
        Ok(self.state.lock().unwrap().schema_version)
    }

    /// The kit's ledger version, read through `schema_ledger_version_for`:
    /// an absent ledger is 0 and `Version(n)` is n. InMemory never fails.
    fn current_schema_version_for(&self, kit_id: &str) -> StorageResult<i32> {
        match self.schema_ledger_version_for(kit_id)? {
            SchemaLedgerVersion::Absent => Ok(0),
            SchemaLedgerVersion::Version(v) => Ok(v),
        }
    }

    /// The ledger's state for `kit_id`. `Absent` until an `open` or `migrate`
    /// on this instance has passed SQL-identifier and kit-ID validation:
    /// `open_existing` and an open refused by that validation leave it absent, while one that
    /// fails after it (a ladder hole, a failed hop) leaves it present, unless
    /// a transaction rollback restores the state the transaction started with.
    /// Once present, `Version` of the kit's entry, 0 when it has none. Reads
    /// the state only: no write turn, no change.
    fn schema_ledger_version_for(&self, kit_id: &str) -> StorageResult<SchemaLedgerVersion> {
        let state = self.state.lock().unwrap();
        Ok(match &state.kit_schema_versions {
            None => SchemaLedgerVersion::Absent,
            Some(ledger) => SchemaLedgerVersion::Version(ledger.get(kit_id).copied().unwrap_or(0)),
        })
    }

    /// Whether the table map holds a table whose key is exactly `name`. There
    /// is no catalog and no case folding: the key is the table's name as
    /// created, so `T` does not find `t`. The reserved `_storagekit_` prefix
    /// is refused exactly, because InMemory holds no kit-internal table.
    /// Reads no registry and writes nothing. Independent of declarations: a
    /// declared table that another kit dropped answers `false`, and `open` at
    /// the declaring kit's current version does not recreate it.
    fn table_exists(&self, name: &str) -> StorageResult<bool> {
        crate::storage::validate_table_exists_name(name, false)?;
        Ok(self.state.lock().unwrap().tables.contains_key(name))
    }

    /// True once a non-empty audit append has materialized the virtual audit
    /// table; `open` does not create it. Reads the state only: no write turn,
    /// no change.
    fn audit_table_exists(&self) -> StorageResult<bool> {
        Ok(self.state.lock().unwrap().audit_table_exists)
    }

    /// Counts the ledger, ordinary and actual dataset catalogs, and sticky
    /// virtual blob/audit tables. Reading takes no write turn and materializes
    /// nothing; the virtual-table flags share State's transaction snapshots.
    fn has_no_tables(&self) -> StorageResult<bool> {
        let state = self.state.lock().map_err(|_| StorageError::BackendError {
            underlying: "has_no_tables: in-memory state lock poisoned".to_string(),
        })?;
        Ok(self.dataset_store.has_no_tables()?
            && state.kit_schema_versions.is_none()
            && state.tables.is_empty()
            && !state.blob_table_exists
            && !state.audit_table_exists)
    }

    /// Read-only registration, validation only. InMemory keeps each table's
    /// declaration in `state.tables` and has no separate registry, so there is
    /// nothing to register and nothing is re-typed: a declaration that does
    /// not match the stored one is refused. Order: `validate_table_names`; the
    /// kit's version in `kit_schema_versions` (0 when the ledger is absent or
    /// has no entry for the kit) must equal `schema.version`
    /// (`frozen schema requires migration: <kit>`); every declared table must
    /// be in the table map with every declared column present at the same
    /// `ColumnType` (`frozen schema is incomplete: <table>`). Extra stored
    /// columns and undeclared tables are accepted. State is unchanged on
    /// success and on every refusal, so there is no write turn and no cache
    /// eviction.
    fn open_existing(&self, schema: &SchemaDeclaration) -> StorageResult<()> {
        schema.validate_table_names()?;
        let state = self.state.lock().unwrap();
        let stored_version = state.kit_version(&schema.kit_id);
        if stored_version != schema.version {
            return Err(StorageError::ConstraintViolation {
                detail: format!("frozen schema requires migration: {}", schema.kit_id),
            });
        }
        for table in &schema.tables {
            let complete = state.tables.get(&table.name).is_some_and(|stored| {
                table.columns.iter().all(|column| {
                    stored
                        .declaration
                        .columns
                        .iter()
                        .any(|held| held.name == column.name && held.column_type == column.column_type)
                })
            });
            if !complete {
                return Err(StorageError::ConstraintViolation {
                    detail: format!("frozen schema is incomplete: {}", table.name),
                });
            }
        }
        Ok(())
    }

    /// Move the per-kit version entry for `old_kit_id` to `new_kit_id` (SPEC
    /// I-7a). The global `schema_version` is a maximum across kits and does
    /// not change. Both kit IDs must be non-empty bytes 0x21..=0x7e; refusal
    /// precedes write admission and ledger access, including for equal IDs or
    /// an absent ledger.
    fn rename_schema_kit(
        &self,
        old_kit_id: &str,
        new_kit_id: &str,
    ) -> StorageResult<SchemaKitRenameOutcome> {
        validate_kit_id(old_kit_id)?;
        validate_kit_id(new_kit_id)?;
        let _turn = self.tx_coord.write_turn();
        let mut state = self.state.lock().unwrap();
        // An absent ledger holds no row for `old_kit_id`: `NoRow`, and the
        // ledger stays absent.
        let Some(ledger) = state.kit_schema_versions.as_mut() else {
            return Ok(SchemaKitRenameOutcome::NoRow);
        };
        let Some(old_version) = ledger.get(old_kit_id).copied() else {
            return Ok(SchemaKitRenameOutcome::NoRow);
        };
        if let Some(new_version) = ledger.get(new_kit_id).copied() {
            return Ok(SchemaKitRenameOutcome::Conflict {
                old_version,
                new_version,
            });
        }
        ledger.remove(old_kit_id);
        ledger.insert(new_kit_id.to_string(), old_version);
        Ok(SchemaKitRenameOutcome::Renamed {
            version: old_version,
        })
    }

    /// Run migrations, evicting this storage's present-read cache at scope end
    /// on success or failure, even after a committed hop. Emits no `TableChange`.
    fn migrate(&self, schema: &SchemaDeclaration) -> StorageResult<()> {
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        // R-85: refuse before the write turn or any state change (see `open`).
        schema.validate_table_names()?;
        let _turn = self.tx_coord.write_turn();
        let mut state = self.state.lock().unwrap();
        // Validation passed: the ledger now exists (see `open`).
        state.ledger_mut();
        apply_migrations_inner(&mut state, schema)?;
        // After a successful ladder only, as in `open`.
        register_declared_indexes(&mut state, &schema.indices);
        Ok(())
    }

    fn transaction(
        &self,
        _isolation: IsolationLevel,
        block: &mut dyn FnMut(&dyn StorageTransaction) -> StorageResult<()>,
    ) -> StorageResult<()> {
        // Notification isolation: take the snapshot
        // BEFORE marking in_transaction, so restoring it on rollback also
        // restores the notification buffer as it was when this level began.
        // For the outermost level that is `in_transaction = false` and empty
        // pending lists. A nested level (the owner opening a transaction
        // inside its own block) finds `in_transaction` already set: it keeps
        // the outer level's buffered events, commits by leaving them buffered
        // for the outer level to emit or discard, and on rollback restores
        // the outer buffer as it stood when the nested level began.
        //
        // Isolation: rollback restores the
        // whole pre-transaction snapshot, so nothing from another thread may
        // write while the block runs. `tx_coord` makes this thread the owner
        // before the snapshot is taken: another thread's transaction and plain
        // writes wait until the outermost level closes, then run in arrival
        // order. This thread re-enters for a nested transaction and writes
        // freely inside its own block.
        //
        // Both guards run on every exit, a panic in `block` included, in
        // reverse declaration order: the snapshot is restored first, then the
        // level is closed, so no other thread can see a panicked block's
        // partial writes or wait forever for its transaction.
        self.tx_coord.enter();
        struct Exit<'a>(&'a TxCoordinator);
        impl Drop for Exit<'_> {
            fn drop(&mut self) { self.0.exit(); }
        }
        let _exit = Exit(&self.tx_coord);
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        struct Restore<'a> {
            state: &'a Mutex<State>,
            rollback_count: &'a Mutex<i64>,
            snapshot: Option<State>,
        }
        impl Drop for Restore<'_> {
            fn drop(&mut self) {
                if let Some(snapshot) = self.snapshot.take() {
                    // A panic while the state lock was held poisons it; the
                    // snapshot replaces the whole state, so the poisoned
                    // contents are not read.
                    *self.state.lock().unwrap_or_else(|p| p.into_inner()) = snapshot;
                    // Record the rollback for introspection (error and panic
                    // paths alike). The counter lives outside `state` so it is
                    // not itself rolled back.
                    *self.rollback_count.lock().unwrap_or_else(|p| p.into_inner()) += 1;
                }
            }
        }
        let (snapshot, nested) = {
            let mut state = self.state.lock().unwrap();
            let snapshot = state.clone();
            let nested = state.in_transaction;
            if !nested {
                // Mark transaction open: writes will buffer notifications.
                state.in_transaction = true;
                state.pending_row_events.clear();
                state.pending_blob_events.clear();
            }
            (snapshot, nested)
        };
        let mut restore = Restore { state: &self.state, rollback_count: &self.rollback_count, snapshot: Some(snapshot) };
        match block(self) {
            Ok(()) => {
                restore.snapshot = None;
                if nested {
                    return Ok(());
                }
                // Commit: drain pending events and emit them now that the
                // writes are committed to the live state.
                let (row_events, blob_events) = {
                    let mut state = self.state.lock().unwrap();
                    state.in_transaction = false;
                    (
                        std::mem::take(&mut state.pending_row_events),
                        std::mem::take(&mut state.pending_blob_events),
                    )
                };
                for ev in row_events { self.hub.emit(ev); }
                for ev in blob_events { self.blob_hub.emit(ev); }
                Ok(())
            }
            Err(e) => {
                // Restore the snapshot (and with it this level's starting
                // notification buffer), discarding this level's writes and
                // events, and count the rollback.
                drop(restore);
                Err(e)
            }
        }
    }
}
