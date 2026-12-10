//! Over 150 lines: one trait impl block (`Storage for SqliteStorage`), which Rust cannot split across files.

use super::*;

impl Storage for SqliteStorage {
    fn configuration(&self) -> &EstateConfiguration {
        &self.config
    }
    fn encryption_pending(&self) -> bool {
        self.encryption_pending
    }
    fn with_bulk_writes(
        &self,
        block: &mut dyn FnMut() -> StorageResult<()>,
    ) -> StorageResult<()> {
        with_bulk_writes::with_bulk_writes(self, BulkWriteOptions::DURABLE, block)
    }
    fn with_bulk_writes_options(
        &self,
        options: BulkWriteOptions,
        block: &mut dyn FnMut() -> StorageResult<()>,
    ) -> StorageResult<()> {
        with_bulk_writes::with_bulk_writes(self, options, block)
    }
    fn with_indices_dropped(
        &self,
        names: &[&str],
        block: &mut dyn FnMut() -> StorageResult<()>,
    ) -> StorageResult<()> {
        with_indices_dropped::with_indices_dropped(self, names, block)
    }
    fn with_deferred_checkpoints(
        &self,
        wal_pages: i64,
        block: &mut dyn FnMut() -> StorageResult<()>,
    ) -> StorageResult<()> {
        with_deferred_checkpoints::with_deferred_checkpoints(self, wal_pages, block)
    }
    fn checkpoint_wal(
        &self,
        mode: crate::WalCheckpointMode,
    ) -> StorageResult<crate::WalCheckpointResult> {
        checkpoint_wal::checkpoint_wal(self, mode)
    }
    fn row_store(&self) -> Arc<dyn RowStore> {
        // One storage-lifetime hot tier; disabled storages read through directly.
        match &self.cache {
            Some(cache) => cache.clone(),
            None => self.base_row_store(),
        }
    }
    fn blob_store(&self) -> Arc<dyn BlobStore> {
        Arc::new(SqliteBlobStore {
            inner: self.inner.clone(),
            tx_coord: self.tx_coord.clone(),
        })
    }
    fn audit_log(&self) -> Arc<dyn AuditLog> {
        Arc::new(SqliteAuditLog {
            inner: self.inner.clone(),
            tx_coord: self.tx_coord.clone(),
        })
    }
    fn observer(&self) -> Arc<dyn StorageObserver> {
        Arc::new(SqliteObserver {
            observers: self.observers.clone(),
        })
    }

    fn capture_inventory_snapshot(
        &self,
        limits: InventorySnapshotLimits,
    ) -> InventorySnapshotResult<InventorySnapshot> {
        // Snapshot reads must begin after any writer transaction ends. The
        // coordinator blocks a different thread's bracket; a same-thread
        // request inside one cannot wait for itself, so it fails closed.
        self.tx_coord.acquire();
        let mut inner = self.inner.lock().unwrap();
        let result = (|| {
            if inner.tx_depth != 0 {
                return Err(InventorySnapshotError::from(StorageError::TransactionConflict {
                    detail: "inventory snapshot requires a fresh SQLite read transaction".to_owned(),
                }));
            }
            // This is deliberately a deferred read transaction, never the
            // BEGIN IMMEDIATE writer helper used by Storage::transaction.
            inner
                .conn
                .execute_batch("BEGIN")
                .map_err(|error| InventorySnapshotError::from(map_sql_err(error, "inventory snapshot begin")))?;
            match capture_sqlite_inventory_snapshot(
                &mut inner,
                &self.config.encryption_config,
                limits,
            ) {
                Ok(snapshot) => {
                    inner
                        .conn
                        .execute_batch("COMMIT")
                        .map_err(|error| InventorySnapshotError::from(map_sql_err(error, "inventory snapshot commit")))?;
                    Ok(snapshot)
                }
                Err(error) => {
                    let _ = inner.conn.execute_batch("ROLLBACK");
                    Err(error)
                }
            }
        })();
        // Keep an enclosing same-thread writer bracket's coordinator claim
        // intact when the snapshot correctly refuses to run inside it.
        let depth = inner.tx_depth;
        drop(inner);
        self.tx_coord.release_if_closed(depth);
        result
    }

    // Schema DDL (open, migrate, rename_schema_kit, replay_ladder) is a write:
    // it takes a `WriteTurn` like the row writers, so a call from another
    // thread waits for an open bracket instead of running inside it and being
    // rolled back with it. The bracket's own thread re-enters and runs inside
    // its bracket.
    /// Apply the schema, evicting this storage's present-read cache at scope end
    /// on success or failure. Emits no `TableChange`; a first open's cache is empty.
    fn open(&self, schema: &SchemaDeclaration) -> StorageResult<()> {
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        // Validate SQL names, then the kit ID, before the write turn, the
        // ledger table or the schema merge is touched.
        schema.validate_table_names()?;
        let _turn = self.tx_coord.write_turn();
        let mut inner = self.inner.lock().map_err(|_| StorageError::BackendError {
            underlying: "open: the connection lock is poisoned".into(),
        })?;
        // `CREATE ... IF NOT EXISTS` of a table that exists writes nothing, so
        // `query_only` alone would let an admitted storage's open succeed.
        inner.require_activated("open")?;
        inner.run_write(|inner| apply_schema(inner, schema))
    }
    fn close(&self) -> StorageResult<()> {
        if let Some(runner) = &self.invalidator { runner.stop(); }
        // Retry a pending synchronous restore once. Its error is dropped:
        // close reports none, and while the restore stays pending SQLite's
        // checkpoint on close is off, so no checkpoint runs at OFF.
        let _ = self
            .inner
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .retry_pending_synchronous_restore("close");
        Ok(()) // connection drops with the storage; nothing buffered.
    }
    fn current_schema_version(&self) -> StorageResult<i32> {
        let guard = self.inner.lock().unwrap();
        let v: i64 = guard
            .conn
            .query_row(
                r#"SELECT MAX("version") FROM "_storagekit_migrations""#,
                [],
                |r| r.get::<_, Option<i64>>(0).map(|o| o.unwrap_or(0)),
            )
            .map_err(|e| StorageError::BackendError {
                underlying: format!("schema version: {e}"),
            })?;
        Ok(v as i32)
    }

    /// The kit's ledger version, read through `schema_ledger_version_for`:
    /// an absent `_storagekit_migrations` is 0, `Version(n)` is n, and every
    /// error from that read propagates.
    fn current_schema_version_for(&self, kit_id: &str) -> StorageResult<i32> {
        match self.schema_ledger_version_for(kit_id)? {
            SchemaLedgerVersion::Absent => Ok(0),
            SchemaLedgerVersion::Version(v) => Ok(v),
        }
    }

    /// The ledger's state for `kit_id` (SPEC I-7). Absent exactly when
    /// `main.sqlite_master` holds no `table` named `_storagekit_migrations`
    /// (ASCII case folded); otherwise the strict row read: no row is
    /// `Version(0)`, an INTEGER is `Version(n)`, any other stored class and
    /// every statement error is `BackendError`. The probe consumes the
    /// `fail_next_catalog_read_for_test` seam as `table_exists` does. Runs on
    /// the connection like a read: no write turn, no write, no registry or
    /// cache change.
    fn schema_ledger_version_for(&self, kit_id: &str) -> StorageResult<SchemaLedgerVersion> {
        #[cfg_attr(not(any(test, feature = "test-support")), allow(unused_mut))]
        let mut guard = self.inner.lock().unwrap();
        #[cfg(any(test, feature = "test-support"))]
        if std::mem::take(&mut guard.fail_next_catalog_read) {
            return Err(StorageError::BackendError {
                underlying: "schema_ledger_version_for: injected catalog read failure".into(),
            });
        }
        if !main_base_table_exists(&guard.conn, "_storagekit_migrations")? {
            return Ok(SchemaLedgerVersion::Absent);
        }
        Ok(SchemaLedgerVersion::Version(
            sqlite_ledger_row_version(&guard.conn, kit_id)?.unwrap_or(0),
        ))
    }

    /// Whether `main` holds a base table named `name` (SPEC I-7). The lookup
    /// is `main.sqlite_master` with the name bound as a parameter and compared
    /// `COLLATE NOCASE`, the same ASCII folding a read applies when it
    /// resolves a quoted table name, so `T` finds `t`. `main` only: an
    /// attached shard and temp tables are not seen. A view or an index of that
    /// name is not a table and answers `false`. The reserved `_storagekit_`
    /// prefix is refused in any ASCII case. The lookup reads no registry,
    /// writes nothing and takes no write turn: it runs on the connection
    /// like a read. A failed catalog statement is returned as the error
    /// `map_sql_err` gives it and is never reported as `false`.
    fn table_exists(&self, name: &str) -> StorageResult<bool> {
        crate::storage::validate_table_exists_name(name, true)?;
        #[cfg_attr(not(any(test, feature = "test-support")), allow(unused_mut))]
        let mut guard = self.inner.lock().unwrap();
        #[cfg(any(test, feature = "test-support"))]
        if std::mem::take(&mut guard.fail_next_catalog_read) {
            return Err(StorageError::BackendError {
                underlying: "table_exists: injected catalog read failure".into(),
            });
        }
        main_base_table_exists(&guard.conn, name)
    }

    /// Whether `main` holds the base table `_storagekit_audit`: the same
    /// `main.sqlite_master` lookup as `table_exists` (`type = 'table'`, name
    /// compared `COLLATE NOCASE`), on the storage's own connection, so a view
    /// or index of that name answers `false`. The name is fixed, so there is no
    /// identifier or prefix check. Writes nothing, takes no write turn and runs
    /// no migration. A failed catalog statement is returned as the error
    /// `map_sql_err` gives it and is never reported as `false`. Consumes the
    /// `fail_next_catalog_read_for_test` seam as `table_exists` does.
    fn audit_table_exists(&self) -> StorageResult<bool> {
        #[cfg_attr(not(any(test, feature = "test-support")), allow(unused_mut))]
        let mut guard = self.inner.lock().unwrap();
        #[cfg(any(test, feature = "test-support"))]
        if std::mem::take(&mut guard.fail_next_catalog_read) {
            return Err(StorageError::BackendError {
                underlying: "audit_table_exists: injected catalog read failure".into(),
            });
        }
        main_base_table_exists(&guard.conn, "_storagekit_audit")
    }

    /// Reads every table in `main`, including kit-internal and SQLite-generated
    /// tables. Views, indexes and attached/temp catalogs do not count. No write
    /// turn, registry access or persistent change; catalog failures propagate.
    fn has_no_tables(&self) -> StorageResult<bool> {
        #[cfg_attr(not(any(test, feature = "test-support")), allow(unused_mut))]
        let mut guard = self.inner.lock().map_err(|_| StorageError::BackendError {
            underlying: "has_no_tables: SQLite connection lock poisoned".to_string(),
        })?;
        #[cfg(any(test, feature = "test-support"))]
        if std::mem::take(&mut guard.fail_next_catalog_read) {
            return Err(StorageError::BackendError {
                underlying: "has_no_tables: injected catalog read failure".into(),
            });
        }
        guard.conn
            .query_row(
                "SELECT NOT EXISTS (SELECT 1 FROM main.sqlite_master WHERE type = 'table')",
                [],
                |row| row.get(0),
            )
            .map_err(|e| map_sql_err(e, "main.sqlite_master"))
    }

    /// Read-only registration (SPEC I-7). Order, and a refusal changes
    /// nothing: `validate_table_names`; the kit's ledger version must equal
    /// `schema.version` (an absent ledger or unknown kit reads 0; other ledger
    /// read errors propagate); every declared table must exist in `main` and carry every
    /// declared column with the native type the SQLite DDL emits for its
    /// `ColumnType`, read from `PRAGMA main.table_xinfo`. A JSON column also
    /// accepts TEXT: shipped migrations declared JSON extension columns as
    /// TEXT while fresh declarations use BLOB, and a current estate must open
    /// without being rewritten. Extra physical columns and undeclared tables
    /// are accepted; keys, constraints and indices are not checked.
    ///
    /// The declarations then register through `register_table_declarations`
    /// under the same rule `open` and `migrate` apply (the first registration
    /// of a table is kept when another kit already owns it; the same kit
    /// replaces), with `record_undo` false. No DDL runs, no table or ledger
    /// row is written, and an enclosing transaction's rollback does not
    /// remove a later registration, even with an identical layout. The inner
    /// lock serializes validation and registry update without a write turn, so
    /// this call does not wait for another thread's open transaction.
    /// Registration-identity checks protect it from that transaction's rollback.
    /// The present-read cache is evicted at scope end because reads now decode
    /// by the registered types.
    fn open_existing(&self, schema: &SchemaDeclaration) -> StorageResult<()> {
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        schema.validate_table_names()?;
        let mut guard = self.inner.lock().unwrap();
        // Probe before reading: only an absent ledger or unknown kit is version
        // zero. Preparation, stepping and decoding errors must reach the caller.
        // Only a `table` in main's catalog is the ledger; a view or other
        // object with the ledger's name reads as no ledger, as in the Swift port.
        let version = if main_base_table_exists(&guard.conn, "_storagekit_migrations")? {
            guard.conn.query_row(
                r#"SELECT "version" FROM "_storagekit_migrations" WHERE "kit_id" = ?"#,
                [&schema.kit_id], |row| row.get::<_, i32>(0),
            ).optional().map_err(|e| map_sql_err(e, "_storagekit_migrations"))?.unwrap_or(0)
        } else {
            0
        };
        if version != schema.version {
            return Err(StorageError::ConstraintViolation {
                detail: format!("frozen schema requires migration: {}", schema.kit_id),
            });
        }
        for table in &schema.tables {
            let incomplete = || StorageError::ConstraintViolation {
                detail: format!("frozen schema is incomplete: {}", table.name),
            };
            // `table_xinfo` lists generated columns too, as the layout probe in
            // `apply_schema` does. An absent table lists no row.
            let mut statement = guard
                .conn
                .prepare(&format!("PRAGMA main.table_xinfo({})", quote_identifier(&table.name)))
                .map_err(|e| map_sql_err(e, &table.name))?;
            let physical: BTreeMap<String, String> = statement
                .query_map([], |row| {
                    Ok((
                        row.get::<_, String>(1)?,
                        row.get::<_, Option<String>>(2)?.unwrap_or_default().to_uppercase(),
                    ))
                })
                .map_err(|e| map_sql_err(e, &table.name))?
                .collect::<rusqlite::Result<_>>()
                .map_err(|e| map_sql_err(e, &table.name))?;
            let complete = !physical.is_empty()
                && table.columns.iter().all(|column| {
                    let stored = physical.get(&column.name).map(String::as_str);
                    stored == Some(native_type(column.column_type))
                        || (column.column_type == ColumnType::Json && stored == Some("TEXT"))
                });
            if !complete {
                return Err(incomplete());
            }
        }
        register_table_declarations(&mut guard, schema, false);
        Ok(())
    }

    /// Move the ledger row for `old_kit_id` to `new_kit_id` (SPEC I-7a). The
    /// presence checks and the UPDATE run under the one connection lock, so
    /// no other ledger write can interleave between the conflict check and
    /// the rewrite; `kit_id` is the table's primary key and the check
    /// guarantees the UPDATE cannot collide. `version` and `applied_at` are
    /// untouched. Once the UPDATE succeeds, the kit's per-table ownership
    /// entries follow it immediately, so a migrate in the same bracket sees
    /// the new owner. The level's shared declaration undo log restores layouts
    /// and ownership on rollback in reverse write order. Both kit IDs must be
    /// non-empty bytes 0x21..=0x7e; refusal precedes write admission and ledger
    /// access, including for equal IDs or an absent ledger.
    fn rename_schema_kit(
        &self,
        old_kit_id: &str,
        new_kit_id: &str,
    ) -> StorageResult<SchemaKitRenameOutcome> {
        validate_kit_id(old_kit_id)?;
        validate_kit_id(new_kit_id)?;
        // DDL write: waits for another thread's open bracket (see `open`).
        let _turn = self.tx_coord.write_turn();
        let mut guard = self.inner.lock().unwrap();
        guard.require_activated("rename_schema_kit")?;
        // Autocommit check around the write (PERSISTENCEKIT_SPEC B-2c).
        guard.run_write(|guard| {
            // "no row" and "row at version 0" must be told apart here, which is
            // why this does not go through `current_schema_version_for`.
            let ledger_version = |kit_id: &str| -> StorageResult<Option<i32>> {
                guard
                    .conn
                    .query_row(
                        r#"SELECT "version" FROM "_storagekit_migrations" WHERE "kit_id" = ?"#,
                        [kit_id],
                        |r| r.get::<_, i64>(0),
                    )
                    .optional()
                    .map(|v| v.map(|v| v as i32))
                    .map_err(|e| StorageError::BackendError {
                        underlying: format!("ledger version: {e}"),
                    })
            };
            let Some(old_version) = ledger_version(old_kit_id)? else {
                return Ok(SchemaKitRenameOutcome::NoRow);
            };
            if let Some(new_version) = ledger_version(new_kit_id)? {
                return Ok(SchemaKitRenameOutcome::Conflict {
                    old_version,
                    new_version,
                });
            }
            guard
                .conn
                .execute(
                    r#"UPDATE "_storagekit_migrations" SET "kit_id" = ? WHERE "kit_id" = ?"#,
                    [new_kit_id, old_kit_id],
                )
                .map_err(|e| StorageError::BackendError {
                    underlying: format!("rename schema kit: {e}"),
                })?;
            // Move only after the ledger UPDATE succeeds. NoRow, Conflict and
            // failed updates cannot change the declaration owner.
            let mut moved_tables = Vec::new();
            for (table, owner) in &mut guard.table_kit_ids {
                if owner == old_kit_id {
                    *owner = new_kit_id.to_string();
                    moved_tables.push(table.clone());
                }
            }
            if guard.tx_depth > 0 {
                guard.table_declaration_undos.push(TableDeclarationUndo::OwnershipRename {
                    tables: moved_tables,
                    old_kit_id: old_kit_id.to_string(),
                    new_kit_id: new_kit_id.to_string(),
                });
            }
            Ok(SchemaKitRenameOutcome::Renamed {
                version: old_version,
            })
        })
    }

    /// Run migrations, evicting this storage's present-read cache at scope end
    /// on success or failure, even after a committed hop. Emits no `TableChange`.
    fn migrate(&self, schema: &SchemaDeclaration) -> StorageResult<()> {
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        // Validate all SQL identifiers, then the kit ID, before write admission
        // or ledger access (see `open`).
        schema.validate_table_names()?;
        // DDL write: waits for another thread's open bracket (see `open`).
        let _turn = self.tx_coord.write_turn();
        let mut inner = self.inner.lock().map_err(|_| StorageError::BackendError {
            underlying: "migrate: the connection lock is poisoned".into(),
        })?;
        inner.require_activated("migrate")?;
        inner.run_write(|inner| apply_schema(inner, schema))
    }

    fn transaction(
        &self,
        _isolation: IsolationLevel,
        block: &mut dyn FnMut(&dyn StorageTransaction) -> StorageResult<()>,
    ) -> StorageResult<()> {
        // BEGIN IMMEDIATE takes the write lock up front so the block's first
        // mutation can't fail on a busy DB mid-transaction. The lock on
        // `inner` is taken only to issue each bracket statement and released
        // before the block runs — the block's sub-stores re-lock per call, so
        // holding it across `block` would deadlock against them.
        //
        // Isolation: `tx_coord` owns the WHOLE bracket across both entry points
        // on this connection — `transaction()` and `append_rows` — not just this
        // function. `acquire()` blocks until any OTHER thread's open bracket
        // fully closes before this call proceeds, so an unrelated concurrent
        // caller's independent transaction can never be silently absorbed as a
        // SAVEPOINT inside this bracket and discarded by this bracket's rollback.
        //
        // Same-thread reentrancy (a block that itself opens a `transaction()`
        // or reaches `append_rows`) is unaffected: `acquire()` returns
        // immediately for the thread that already owns the bracket, and
        // `Inner::nest_begin` takes the SAVEPOINT path whenever `tx_depth` is
        // already ≥ 1.
        //
        // Plain writes: `block` receives this storage itself, so its sub-stores
        // are the same ones any other caller gets. What keeps another thread's
        // plain write out of this bracket is the `WriteTurn` each writer takes:
        // it waits until the bracket closes, then runs on its own, in arrival
        // order. This thread's writes, through any handle on this storage, run
        // inside the bracket.
        self.tx_coord.acquire();
        let mut inner = self.inner.lock().unwrap();
        if let Err(error) = inner.require_activated("transaction") {
            let depth = inner.tx_depth;
            drop(inner);
            self.tx_coord.release_if_closed(depth);
            return Err(error);
        }
        if let Err(e) = inner.nest_begin() {
            // Failed before opening anything (or failed to add a further
            // nested level) — release ownership if that leaves depth at 0,
            // otherwise the owning thread keeps it for its still-open outer
            // bracket.
            let depth = inner.tx_depth;
            drop(inner);
            self.tx_coord.release_if_closed(depth);
            return Err(map_sql_err(e, "transaction"));
        }
        drop(inner);
        // Unwind guard: a panic in `block` rolls this level back and releases
        // ownership on the way out. Without it the owner stays set and every
        // other thread's write waits forever for a bracket nobody can close.
        // The normal paths below disarm it and close the level themselves.
        struct Unwind<'a> {
            inner: &'a Mutex<Inner>,
            coord: &'a TxCoordinator,
            armed: bool,
        }
        impl Drop for Unwind<'_> {
            fn drop(&mut self) {
                if self.armed {
                    let mut inner = self.inner.lock().unwrap_or_else(|p| p.into_inner());
                    inner.nest_rollback();
                    let depth = inner.tx_depth;
                    drop(inner);
                    // A panic while a sub-store held the lock poisoned it; the
                    // level is rolled back, so later callers may use it.
                    self.inner.clear_poison();
                    self.coord.release_if_closed(depth);
                }
            }
        }
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        let mut unwind = Unwind { inner: &self.inner, coord: &self.tx_coord, armed: true };
        let outcome = block(self);
        unwind.armed = false;
        match outcome {
            Ok(()) => {
                let mut inner = self.inner.lock().unwrap();
                let result = inner.nest_commit();
                let depth = inner.tx_depth;
                drop(inner);
                self.tx_coord.release_if_closed(depth);
                result
            }
            Err(e) => {
                // Best-effort rollback; surface the block's error regardless.
                let mut inner = self.inner.lock().unwrap();
                inner.nest_rollback();
                let depth = inner.tx_depth;
                drop(inner);
                self.tx_coord.release_if_closed(depth);
                Err(e)
            }
        }
    }

    /// Dataset store override: returns a `SqliteDatasetStoreShim` that shares
    /// the same `Arc<Mutex<Inner>>` connection as all other SQLite stores.
    /// This ensures dataset DDL and row operations are serialized on the same
    /// connection and participate in the WAL write-lock protocol. Shares
    /// `tx_coord` too, so `append_rows`'s transaction bracket is
    /// owner-tracked the same as every other entry point.
    fn dataset_store(&self) -> StorageResult<Arc<dyn crate::dataset_store::DatasetStore>> {
        Ok(Arc::new(SqliteDatasetStoreShim {
            inner: self.inner.clone(),
            tx_coord: self.tx_coord.clone(),
        }))
    }

    /// The shard merge (see `Storage::merge_shard`). The bracket is attach,
    /// BEGIN IMMEDIATE, copy, COMMIT (ROLLBACK on failure), then DETACH,
    /// which runs on every path: a shard left attached would make the next
    /// merge's ATTACH fail. The merge owns that transaction, so it is refused
    /// inside the caller's own (see `Storage::merge_shard`).
    ///
    /// The shard is keyed with this estate's whole-file key, the key the
    /// connection was opened with (an explicit FullDatabase key, or the
    /// install `db.key` adopted at open), so the key never leaves the kit
    /// and a shard written under the same key decrypts. A plaintext estate
    /// attaches `KEY ''` (see `attach_shard`). An absent or zero-byte shard path
    /// whose `<path>.pre-encryption` aside holds an estate is refused with the R-93
    /// guard text before the ATTACH, which would otherwise create the shard or key
    /// the zero-byte file as a new database (R-123). After a keyed ATTACH an
    /// inactive or unreadable cipher status on `shard` is refused with the shard
    /// detached (K-333), as the Swift `mergeShard` does.
    ///
    /// Every return, including refusal and failure, evicts this storage's own
    /// present-read cache entries. The caller's raw SQL emits no `TableChange`,
    /// so other observers are not notified.
    fn merge_shard(&self, shard_path: &str, copy_sql: &[String]) -> StorageResult<()> {
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        let key_hex = self.config.encryption_config.full_database_key_hex()?;
        // The pre-encryption orphan guard (R-93, ESTATEENCRYPTION § 4.1) runs
        // before the ATTACH below. ATTACH creates a missing file and treats a
        // zero-byte one as a new database, so an absent or zero-byte shard beside
        // an orphaned estate aside is refused here (R-123), with nothing attached
        // or written.
        crate::encryption::refuse_pre_encryption_orphan(std::path::Path::new(shard_path))?;
        // A DDL-class write: waits for another thread's open bracket and
        // keeps a bracket from opening under the merge (see `open`).
        let _turn = self.tx_coord.write_turn();
        let mut guard = self.inner.lock().unwrap();
        guard.require_activated("merge_shard")?;
        if guard.tx_depth > 0 {
            // This thread's own bracket is open (`write_turn` let it straight
            // in). BEGIN IMMEDIATE would fail here, and a shard attached at this
            // point could not be detached until the bracket ends, so it would stay
            // attached. Refuse before touching the connection so the open
            // transaction is left exactly as it was.
            return Err(StorageError::BackendError {
                underlying: "merge_shard cannot run inside a transaction: it opens its own, and a shard attached inside one cannot be detached"
                    .to_string(),
            });
        }
        guard.run_write(|inner| {
            attach_shard(&inner.conn, shard_path, key_hex.as_deref())?;
            let merged = (|| -> StorageResult<()> {
                inner.conn.execute_batch("BEGIN IMMEDIATE").map_err(|e| map_sql_err(e, "<merge shard>"))?;
                for sql in copy_sql {
                    if let Err(e) = inner.conn.execute_batch(sql) {
                        let _ = inner.conn.execute_batch("ROLLBACK");
                        return Err(map_sql_err(e, "<merge shard>"));
                    }
                }
                if let Err(e) = inner.conn.execute_batch("COMMIT") {
                    let _ = inner.conn.execute_batch("ROLLBACK");
                    return Err(map_sql_err(e, "<merge shard>"));
                }
                Ok(())
            })();
            let _ = inner.conn.execute_batch("DETACH DATABASE shard");
            merged
        })
    }

    /// Freelist pages × page size, plus the WAL file's current size — the
    /// filesystem bytes a checkpoint + VACUUM pass would release. Read-only
    /// (two PRAGMAs + one file stat); safe for status polling.
    fn estimated_reclaimable_bytes(
        &self,
    ) -> Result<i64, crate::maintenance::MaintenanceError> {
        use crate::maintenance::MaintenanceError as ME;
        let guard = self.inner.lock().unwrap();
        let pragma = |name: &str| -> Result<i64, ME> {
            guard
                .conn
                .query_row(&format!("PRAGMA {name}"), [], |r| r.get::<_, i64>(0))
                .map_err(|e| ME::BackendFailure {
                    reason: format!("pragma {name}: {e}"),
                })
        };
        let page_size = pragma("page_size")?;
        let freelist = pragma("freelist_count")?;
        let path = match &self.config.backend {
            BackendConfiguration::Sqlite { path, .. } => path.clone(),
            _ => String::new(),
        };
        Ok(freelist * page_size + maintenance_file_bytes(&format!("{path}-wal")))
    }

    /// WAL checkpoint (TRUNCATE) + VACUUM with the four-phase contract
    /// declared in `crate::maintenance`: quiescence check, disk-capacity
    /// preflight, per-phase progress, phase-boundary cancellation, and
    /// post-operation introspection.
    ///
    /// Runs while holding the inner connection Mutex: no row/blob operation
    /// can interleave, so the quiescence check (`is_autocommit`) is
    /// authoritative for this process.
    fn perform_maintenance(
        &self,
        progress: Option<&(dyn Fn(crate::maintenance::MaintenanceProgress) + Send + Sync)>,
        should_cancel: Option<&(dyn Fn() -> bool + Send + Sync)>,
    ) -> Result<crate::maintenance::MaintenanceReport, crate::maintenance::MaintenanceError>
    {
        use crate::maintenance::{
            MaintenanceError as ME, MaintenancePhase as MP, MaintenanceProgress,
            MaintenanceReport,
        };
        let started = std::time::Instant::now();
        let total_phases = 4usize;
        let enter = |phase: MP, completed: usize| -> Result<(), ME> {
            if let Some(cancel) = should_cancel {
                if cancel() {
                    return Err(ME::Cancelled { at_phase: phase });
                }
            }
            if let Some(report) = progress {
                report(MaintenanceProgress {
                    phase,
                    completed_phases: completed,
                    total_phases,
                });
            }
            Ok(())
        };
        let path = match &self.config.backend {
            BackendConfiguration::Sqlite { path, .. } => path.clone(),
            _ => String::new(),
        };
        let wal_path = format!("{path}-wal");

        let mut guard = self.inner.lock().unwrap();
        guard
            .require_activated("perform_maintenance")
            .map_err(|e| ME::BackendFailure { reason: e.to_string() })?;
        let pragma = |name: &str| -> Result<i64, ME> {
            guard
                .conn
                .query_row(&format!("PRAGMA {name}"), [], |r| r.get::<_, i64>(0))
                .map_err(|e| ME::BackendFailure {
                    reason: format!("pragma {name}: {e}"),
                })
        };

        // Phase 1 — preflight: quiescence, baselines, disk capacity.
        enter(MP::Preflight, 0)?;
        if !guard.conn.is_autocommit() {
            return Err(ME::NotQuiescent {
                reason: "a transaction is open on the estate connection".to_string(),
            });
        }
        let page_size = pragma("page_size")?;
        let page_count_before = pragma("page_count")?;
        let freelist_before = pragma("freelist_count")?;
        let file_before = maintenance_file_bytes(&path);
        let wal_before = maintenance_file_bytes(&wal_path);
        // VACUUM rewrites the live pages into a temporary database before
        // swapping it in, so the volume needs at least the live-content size
        // free. Best-effort: when the volume capacity cannot be read (None),
        // VACUUM proceeds and its own failure is still surfaced.
        let required_bytes = (page_count_before - freelist_before) * page_size;
        if let Some(available) = maintenance_volume_available_bytes(&path) {
            if available < required_bytes {
                return Err(ME::InsufficientDiskCapacity {
                    required_bytes,
                    available_bytes: available,
                });
            }
        }

        // Phase 2 — WAL checkpoint. TRUNCATE flushes every frame into the
        // main database file and truncates the WAL to zero bytes, so the
        // subsequent VACUUM operates on the complete committed state and the
        // WAL's disk footprint is released along with the freelist pages.
        enter(MP::WalCheckpoint, 1)?;
        guard
            .conn
            .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
            .map_err(|e| ME::BackendFailure {
                reason: format!("wal_checkpoint failed: {e}"),
            })?;

        // Phase 3 — VACUUM. Atomic at the SQLite level; never interrupted
        // mid-flight (cancellation was honoured at the phase boundary).
        enter(MP::Vacuum, 2)?;
        guard
            .conn
            .execute_batch("VACUUM")
            .map_err(|e| ME::BackendFailure {
                reason: format!("VACUUM failed: {e}"),
            })?;

        // Phase 4 — post-operation introspection. VACUUM itself commits
        // through the WAL in WAL mode, so a second TRUNCATE checkpoint runs
        // first — without it the rewritten pages would sit in a fresh WAL
        // file and the filesystem would not see the reclaim.
        enter(MP::Introspection, 3)?;
        guard
            .conn
            .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
            .map_err(|e| ME::BackendFailure {
                reason: format!("post-VACUUM wal_checkpoint failed: {e}"),
            })?;
        let page_count_after = pragma("page_count")?;
        let freelist_after = pragma("freelist_count")?;
        let file_after = maintenance_file_bytes(&path);
        let wal_after = maintenance_file_bytes(&wal_path);
        let reclaimed = ((file_before + wal_before) - (file_after + wal_after)).max(0);
        Ok(MaintenanceReport {
            backend: "sqlite".to_string(),
            performed: true,
            note: None,
            page_size_bytes: page_size,
            page_count_before,
            page_count_after,
            freelist_pages_before: freelist_before,
            freelist_pages_after: freelist_after,
            file_size_bytes_before: file_before,
            file_size_bytes_after: file_after,
            wal_bytes_before: wal_before,
            wal_bytes_after: wal_after,
            reclaimed_bytes: reclaimed,
            duration_seconds: started.elapsed().as_secs_f64(),
        })
    }
}
