//! `impl Storage for PostgresStorage`.
//! Over 150 lines: one trait impl block, which Rust keeps whole.

use super::*;

impl Storage for PostgresStorage {
    /// PostgreSQL page reclamation is server-managed (autovacuum); the
    /// client cannot meaningfully estimate reclaimable bytes without
    /// superuser-level pgstattuple access, so the estimate is 0 (explicit
    /// per-backend contract).
    fn estimated_reclaimable_bytes(
        &self,
    ) -> Result<i64, crate::maintenance::MaintenanceError> {
        Ok(0)
    }

    /// Explicit no-op: dead-tuple reclamation and WAL recycling are the
    /// server's responsibility (autovacuum / checkpointer). Client-driven
    /// VACUUM FULL takes an ACCESS EXCLUSIVE lock and is an operator
    /// decision, not a substrate maintenance primitive.
    fn perform_maintenance(
        &self,
        _progress: Option<&(dyn Fn(crate::maintenance::MaintenanceProgress) + Send + Sync)>,
        _should_cancel: Option<&(dyn Fn() -> bool + Send + Sync)>,
    ) -> Result<crate::maintenance::MaintenanceReport, crate::maintenance::MaintenanceError>
    {
        Ok(crate::maintenance::MaintenanceReport::no_op(
            "postgresql",
            "physical reclamation is server-managed (autovacuum); no client-side maintenance is performed",
        ))
    }

    fn configuration(&self) -> &EstateConfiguration {
        &self.config
    }
    fn row_store(&self) -> Arc<dyn RowStore> {
        match &self.cache {
            Some(cache) => cache.clone(),
            None => self.base_row_store(),
        }
    }
    fn blob_store(&self) -> Arc<dyn BlobStore> {
        Arc::new(PgBlobStore {
            pool: self.pool.clone(),
            observers: self.observers.clone(),
        })
    }
    fn audit_log(&self) -> Arc<dyn AuditLog> {
        Arc::new(PgAuditLog {
            pool: self.pool.clone(),
        })
    }
    fn observer(&self) -> Arc<dyn StorageObserver> {
        Arc::new(PgObserver {
            observers: self.observers.clone(),
        })
    }

    fn capture_inventory_snapshot(
        &self,
        limits: InventorySnapshotLimits,
    ) -> InventorySnapshotResult<InventorySnapshot> {
        // One checked-out connection remains pinned from BEGIN through both
        // table scans. A pool-level transaction cannot give this guarantee.
        let mut connection = self.pool.checkout().map_err(InventorySnapshotError::from)?;
        let schema = self.schema.lock().unwrap().schema.clone();
        let result = (|| {
            connection
                .get_mut()
                .batch_execute("BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")
                .map_err(|error| InventorySnapshotError::from(map_pg_err(error, "inventory snapshot begin")))?;
            match capture_postgres_inventory_snapshot(connection.get_mut(), schema.as_ref(), &self.config.encryption_config, limits) {
                Ok(snapshot) => {
                    connection
                        .get_mut()
                        .batch_execute("COMMIT")
                        .map_err(|error| InventorySnapshotError::from(map_pg_err(error, "inventory snapshot commit")))?;
                    Ok(snapshot)
                }
                Err(error) => {
                    let _ = connection.get_mut().batch_execute("ROLLBACK");
                    Err(error)
                }
            }
        })();
        result
    }

    /// Apply the schema, evicting this storage's present-read cache at scope end
    /// on success or failure. Emits no `TableChange`; a first open's cache is empty.
    fn open(&self, schema: &SchemaDeclaration) -> StorageResult<()> {
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        // Validate SQL names, then the kit ID, before a connection is checked
        // out, the advisory lock is taken or the shared declaration is merged.
        schema.validate_table_names()?;
        let mut conn = self.checkout()?;
        apply_schema(&mut conn, &self.schema, schema)
    }
    fn close(&self) -> StorageResult<()> {
        if let Some(runner) = &self.invalidator { runner.stop(); }
        self.pool.close();
        Ok(())
    }
    /// The global `schema_version` key: the maximum across kits (SPEC I-7).
    /// 0 for a fresh estate; a non-integer value is `CorruptStoredValue`
    /// (`read_meta_version`).
    fn current_schema_version(&self) -> StorageResult<i32> {
        let mut conn = self.checkout()?;
        read_meta_version(conn.get_mut(), "schema_version")
    }
    /// The per-kit key `schema_version:<kit_id>`, read through
    /// `schema_ledger_version_for`: an absent `_storagekit_meta` is 0,
    /// `Version(n)` is n, and every error (a closed pool's
    /// `BackendUnavailable`, `CorruptStoredValue`, a failed statement)
    /// propagates.
    fn current_schema_version_for(&self, kit_id: &str) -> StorageResult<i32> {
        match self.schema_ledger_version_for(kit_id)? {
            SchemaLedgerVersion::Absent => Ok(0),
            SchemaLedgerVersion::Version(v) => Ok(v),
        }
    }

    /// The ledger's state for `kit_id` (SPEC I-7): `read_meta_ledger` for
    /// the key `schema_version:<kit_id>`, probe and read on one checked-out
    /// connection. Absent exactly when no base or partitioned table
    /// `_storagekit_meta` resolves on the pool's search path; a present ledger
    /// with no row for the kit is `Version(0)`; a non-integer value is
    /// `CorruptStoredValue`. A closed pool is `BackendUnavailable` from the
    /// checkout. Writes nothing and creates no `_storagekit_meta`.
    fn schema_ledger_version_for(&self, kit_id: &str) -> StorageResult<SchemaLedgerVersion> {
        let mut conn = self.checkout()?;
        read_meta_ledger(conn.get_mut(), &format!("schema_version:{kit_id}"))
    }

    /// Whether the estate schema holds a base table named `name` (SPEC I-7).
    /// The lookup is `pg_class` at `to_regclass(quote_ident($1))`, the name
    /// bound as a parameter. It resolves through the pool's pinned
    /// `search_path` and quotes the name, exactly as a read resolves it, so it
    /// is case-sensitive: `T` does not find `t`. Present iff a row exists with
    /// `relkind` `r` (table) or `p` (partitioned table); a view, an index or a
    /// sequence of that name answers `false`. The reserved `_storagekit_`
    /// prefix is refused exactly. It reads no registry and writes nothing. A
    /// closed pool is `BackendUnavailable` and a failed statement is its
    /// mapped error; neither is reported as `false`.
    fn table_exists(&self, name: &str) -> StorageResult<bool> {
        crate::storage::validate_table_exists_name(name, false)?;
        base_table_exists(self.checkout()?.get_mut(), name)
    }

    /// Whether the estate schema holds the base table `_storagekit_audit`.
    /// Every open on a durable runner creates that table before the ladder
    /// (PERSISTENCEKIT_SPEC "Before the ladder"); this port does so in
    /// `apply_schema`. The lookup is the `pg_class` probe `table_exists` runs
    /// (`relkind` `r` or `p`, resolved through the pool's pinned
    /// `search_path`), on one checked-out connection, so a view of that name
    /// answers `false`. The name is fixed, so there is no identifier or
    /// prefix check. Writes nothing and runs no migration. A closed pool is
    /// `BackendUnavailable` and a failed statement is its mapped error;
    /// neither is reported as `false`.
    fn audit_table_exists(&self) -> StorageResult<bool> {
        base_table_exists(self.checkout()?.get_mut(), "_storagekit_audit")
    }

    /// Reads the whole database's catalog, not just the pinned search path:
    /// any ordinary, partitioned or foreign table in a user schema counts.
    /// PostgreSQL reserves the literal `pg_` namespace prefix for system,
    /// TOAST and temporary schemas; `left` avoids LIKE's underscore wildcard.
    /// Issues no writes or DDL of its own. The pool still creates `moot` on
    /// its first connection (I-9a). Checkout and catalog errors propagate.
    fn has_no_tables(&self) -> StorageResult<bool> {
        let mut conn = self.checkout()?;
        conn.get_mut()
            .query_one(
                "SELECT NOT EXISTS (\
                     SELECT 1 FROM pg_catalog.pg_class c \
                     JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace \
                     WHERE c.relkind IN ('r', 'p', 'f') \
                       AND n.nspname <> 'information_schema' \
                       AND left(n.nspname, 3) <> 'pg_'\
                 )",
                &[],
            )
            .and_then(|row| row.try_get(0))
            .map_err(|e| map_pg_err(e, "pg_class"))
    }

    /// Read-only registration (SPEC I-7). Order, and a refusal changes
    /// nothing: `validate_table_names`; the kit's `schema_version:<kit>` ledger
    /// value in `_storagekit_meta` must equal `schema.version` (an unknown kit
    /// or an estate with no ledger table reads 0); every declared table must
    /// be a base table on the pool's search path with every declared column
    /// present at the type the PostgreSQL DDL emits for its `ColumnType`
    /// (`catalog_type_name`, compared with `format_type` from `pg_attribute`).
    /// Extra physical columns and undeclared tables are accepted; keys,
    /// constraints and indices are not checked.
    ///
    /// The declarations then merge into the registry the readers use with
    /// `merge_declarations`, the same rule `open` and `migrate` apply on this
    /// backend (a same-named table's declaration is replaced; the first
    /// declaration's kit metadata stays). No DDL runs, no `_storagekit_*`
    /// table is created, and no ledger, meta or audit row is written. No
    /// advisory lock is taken: nothing persistent changes. The present-read
    /// cache is evicted at scope end because reads now decode by the
    /// registered types.
    fn open_existing(&self, schema: &SchemaDeclaration) -> StorageResult<()> {
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        schema.validate_table_names()?;
        let mut conn = self.checkout()?;
        let client = conn.get_mut();
        if read_meta_version_if_present(client, &format!("schema_version:{}", schema.kit_id))?
            != schema.version
        {
            return Err(StorageError::ConstraintViolation {
                detail: format!("frozen schema requires migration: {}", schema.kit_id),
            });
        }
        for table in &schema.tables {
            // Base tables only (`relkind` r or p): a view resolves through
            // `to_regclass` and lists columns too, but is not a table the
            // estate holds. `format_type` uses catalog names, not DDL aliases,
            // so compare against the explicit native-type catalog mapping.
            let rows = client
                .query(
                    "SELECT a.attname::text, format_type(a.atttypid, a.atttypmod) \
                     FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid \
                     WHERE a.attrelid = to_regclass($1) AND c.relkind IN ('r', 'p') \
                       AND a.attnum > 0 AND NOT a.attisdropped",
                    &[&quote_identifier(&table.name)],
                )
                .map_err(|e| map_pg_err(e, &table.name))?;
            let physical: BTreeMap<String, String> =
                rows.iter().map(|row| (row.get(0), row.get(1))).collect();
            let complete = !physical.is_empty()
                && table.columns.iter().all(|column| {
                    physical
                        .get(&column.name)
                        .is_some_and(|stored| stored == catalog_type_name(column.column_type))
                });
            if !complete {
                return Err(StorageError::ConstraintViolation {
                    detail: format!("frozen schema is incomplete: {}", table.name),
                });
            }
        }
        merge_declarations(&mut self.schema.lock().unwrap().schema, schema);
        Ok(())
    }

    /// Move the per-kit version key `schema_version:<old_kit_id>` to
    /// `schema_version:<new_kit_id>` (SPEC I-7a). The presence checks and
    /// the UPDATE run in one transaction on one connection, so the conflict
    /// check and the rewrite are atomic. The global `schema_version` key is
    /// a maximum across kits and does not change. Both kit IDs must be
    /// non-empty bytes 0x21..=0x7e; refusal precedes pool checkout, transaction
    /// creation and ledger access, including for equal IDs or an absent ledger.
    fn rename_schema_kit(
        &self,
        old_kit_id: &str,
        new_kit_id: &str,
    ) -> StorageResult<SchemaKitRenameOutcome> {
        validate_kit_id(old_kit_id)?;
        validate_kit_id(new_kit_id)?;
        let mut conn = self.checkout()?;
        let client = conn.get_mut();
        let mut txn = client.transaction().map_err(|e| StorageError::BackendError {
            underlying: format!("rename schema kit begin: {}", pg_err_text(&e)),
        })?;
        // "no key" and "key at version 0" must be told apart here, which is
        // why this does not go through `current_schema_version_for`.
        let mut ledger_version = |kit_id: &str| -> StorageResult<Option<i32>> {
            let kit_key = format!("schema_version:{}", kit_id);
            let rows = txn
                .query(
                    r#"SELECT "value" FROM "_storagekit_meta" WHERE "key" = $1"#,
                    &[&kit_key],
                )
                .map_err(|e| StorageError::BackendError {
                    underlying: format!("ledger version: {}", pg_err_text(&e)),
                })?;
            match rows.first() {
                None => Ok(None),
                Some(r) => {
                    let s: String = read_cell(r, 0, "_storagekit_meta", "value")?;
                    s.parse::<i32>()
                        .map(Some)
                        .map_err(|_| StorageError::CorruptStoredValue {
                            table: "_storagekit_meta".to_string(),
                            column: "value".to_string(),
                            stored_text: s.clone(),
                        })
                }
            }
        };
        let outcome = match ledger_version(old_kit_id)? {
            None => SchemaKitRenameOutcome::NoRow,
            Some(old_version) => match ledger_version(new_kit_id)? {
                Some(new_version) => SchemaKitRenameOutcome::Conflict {
                    old_version,
                    new_version,
                },
                None => {
                    let old_key = format!("schema_version:{}", old_kit_id);
                    let new_key = format!("schema_version:{}", new_kit_id);
                    txn.execute(
                        r#"UPDATE "_storagekit_meta" SET "key" = $1 WHERE "key" = $2"#,
                        &[&new_key, &old_key],
                    )
                    .map_err(|e| StorageError::BackendError {
                        underlying: format!("rename schema kit: {}", pg_err_text(&e)),
                    })?;
                    SchemaKitRenameOutcome::Renamed {
                        version: old_version,
                    }
                }
            },
        };
        txn.commit().map_err(|e| StorageError::BackendError {
            underlying: format!("rename schema kit commit: {}", pg_err_text(&e)),
        })?;
        Ok(outcome)
    }

    /// Run migrations, evicting this storage's present-read cache at scope end
    /// on success or failure, even after a committed hop. Emits no `TableChange`.
    fn migrate(&self, schema: &SchemaDeclaration) -> StorageResult<()> {
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        // R-85: refuse before anything runs (see `open`).
        schema.validate_table_names()?;
        let mut conn = self.checkout()?;
        apply_schema(&mut conn, &self.schema, schema)
    }

    fn transaction(
        &self,
        isolation: IsolationLevel,
        block: &mut dyn FnMut(&dyn StorageTransaction) -> StorageResult<()>,
    ) -> StorageResult<()> {
        // Check out ONE connection for the entire transaction bracket. BEGIN,
        // all DML inside the block, and COMMIT/ROLLBACK all execute on this
        // single connection. Sub-stores in the block receive a
        // PgTransactionContext that wraps this same connection (via
        // Arc<Mutex<PooledClient>>), so every statement participates in the
        // same PostgreSQL transaction.
        //
        // One connection is acquired up front and wrapped in a
        // PgTransactionContext; every sub-store call inside the block routes
        // through that context's shared connection. The single-connection
        // contract is what makes the transaction real.
        let begin = match isolation {
            IsolationLevel::ReadCommitted => "BEGIN ISOLATION LEVEL READ COMMITTED",
            IsolationLevel::RepeatableRead => "BEGIN ISOLATION LEVEL REPEATABLE READ",
            IsolationLevel::Serializable => "BEGIN ISOLATION LEVEL SERIALIZABLE",
        };
        let mut bracket_conn = self.checkout()?;
        let state = Arc::new(TxState::default());
        if let Err(e) = bracket_conn.get_mut().batch_execute(begin) {
            state.changes.lock().unwrap().discard();
            // A failed BEGIN leaves no transaction open; ROLLBACK only warns
            // and confirms the connection is usable. If it fails too, the
            // connection is discarded rather than recycled.
            if bracket_conn.get_mut().batch_execute("ROLLBACK").is_err() {
                bracket_conn.discard();
            }
            return Err(map_pg_err(e, "transaction"));
        }

        // Wrap the bracket connection in an Arc<Mutex> so PgTransactionContext
        // and its sub-stores can share it without lifetime coupling. The one
        // TxState (B-2c) is built here and shared with every sub-store.
        let shared = Arc::new(Mutex::new(bracket_conn));
        let ctx = PgTransactionContext {
            conn: TxConn {
                client: shared.clone(),
                state: state.clone(),
            },
            schema: self.schema.clone(),
            observers: self.observers.clone(),
            encryption_config: self.config.encryption_config.clone(),
        };

        // A panic inside the block would otherwise drop `shared` and check the
        // connection back in with its transaction still open, so the next
        // borrower's statements would run inside it. The guard discards the
        // bracket connection on unwind instead; it is disarmed once the
        // outcome is known, so a transaction run from a Drop during another
        // panic keeps its connection.
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        let mut unwind = DiscardBracketOnUnwind { conn: shared.clone(), state: state.clone(), armed: true };

        let outcome = match run_block_then_gate(&ctx, block) {
            Ok(()) => {
                let mut conn = shared.lock().unwrap();
                if let Err(e) = conn.get_mut().batch_execute("COMMIT") {
                    state.changes.lock().unwrap().discard();
                    // A failed COMMIT ends the transaction on the server.
                    // ROLLBACK confirms the connection is usable (outside a
                    // transaction it only warns); if it fails too, the
                    // connection is in an unknown state and is discarded
                    // rather than recycled.
                    if conn.get_mut().batch_execute("ROLLBACK").is_err() {
                        conn.discard_in_place();
                    }
                    Err(map_pg_err(e, "transaction"))
                } else {
                    let changes = state.changes.lock().unwrap().drain();
                    for change in changes {
                        match change {
                            PgPendingChange::Row(change) => ctx.observers.emit(&change),
                            PgPendingChange::Blob(change) => ctx.observers.blobs.emit(change),
                        }
                    }
                    Ok(())
                }
            }
            Err(block_err) => {
                state.changes.lock().unwrap_or_else(|p| p.into_inner()).discard();
                // Best-effort ROLLBACK on the bracket connection. If ROLLBACK
                // fails the connection is in an unknown state; discard it
                // in place (free the pool slot, never return it to the pool)
                // while sub-stores may still hold Arc clones of it.
                let mut conn = shared.lock().unwrap_or_else(|p| p.into_inner());
                if conn.get_mut().batch_execute("ROLLBACK").is_err() {
                    conn.discard_in_place();
                }
                // Surface the block's error regardless of rollback success.
                Err(block_err)
            }
        };
        unwind.armed = false;
        outcome
    }

    /// Dataset store override: returns a `PgDatasetStore` that shares the
    /// connection pool and dataset schema cache with this `PostgresStorage`.
    ///
    /// Overrides the default `FeatureGated` throw from the `Storage` trait's
    /// default implementation. PostgreSQL has full DatasetStore conformance
    /// The store is cheap to create — no connection is acquired
    /// here; connections are checked out per operation from the shared pool.
    fn dataset_store(&self) -> StorageResult<Arc<dyn crate::dataset_store::DatasetStore>> {
        Ok(Arc::new(PgDatasetStore {
            pool: self.pool.clone(),
            schemas: self.dataset_schemas.clone(),
            observers: self.observers.clone(),
            cache: self.cache.clone(),
        }))
    }
}
