//! `SqliteStorage`'s audit chronology repair and schema ladder replay.

use super::*;

impl SqliteStorage {
    /// Explicitly add missing split HLC and reason columns, recover incomplete
    /// audit tuples, rebuild damaged chronology indexes, drop packed indexes and
    /// normalize an existing migration ledger without creating one.
    /// Requires a real audit table and its event_id, hlc and row_id columns; any
    /// non-INTEGER packed HLC is refused before mutation. Count and UPDATE bypass
    /// indexes; index health compares actual entries against the table.
    /// Owns BEGIN IMMEDIATE outside a caller transaction; inside one, releases a
    /// savepoint without committing the caller's transaction. Failure rolls back
    /// this transaction level. Ordinary open is unchanged; no schema stamp or
    /// observer notification is emitted. A healthy estate performs no DML/DDL.
    /// Recovery uses the shipped packed decoder (40 physical, 16 logical and
    /// signed 8 node bits), preserving intact full-width tuples in complete layouts.
    /// `now_ms` is caller-supplied signed Unix-epoch milliseconds, formatted once
    /// as UTC TEXT with three fractional digits and clamped to years 0001–9999.
    /// A canonical `1970-01-01T00:00:00.000Z` returns `StorageError::InvalidConfiguration`
    /// before write admission, even for a healthy estate or absent ledger, so a
    /// sentinel replacement cannot remain a sentinel and require another UPDATE.
    /// INTEGER zero and epoch TEXT ledger sentinels take this supplied timestamp;
    /// other signed epoch milliseconds normalize exactly, and other TEXT is untouched.
    pub fn repair_audit_chronology(&self, now_ms: i64) -> StorageResult<AuditChronologyRepairReport> {
        let timestamp = format_iso8601(now_ms);
        if timestamp == "1970-01-01T00:00:00.000Z" {
            return Err(StorageError::InvalidConfiguration {
                reason: "audit chronology repair now must not format to the epoch sentinel".into(),
            });
        }
        let _turn = self.tx_coord.write_turn();
        let mut guard = self.inner.lock().unwrap();
        guard.require_activated("repair_audit_chronology")?;
        guard.run_write(|inner| in_one_level(inner, |conn| {
            repair_audit_chronology_in_transaction(conn, &timestamp)
        }))
    }

    /// The columns `schema`'s ladder adds from `from_version` up that this
    /// file lacks. Empty when the objects behind the ledger row all exist.
    /// The ledger row says which version was stamped; this says whether
    /// the objects behind it exist, which is the question a repair has to
    /// ask.
    pub fn missing_ladder_columns(
        &self,
        schema: &SchemaDeclaration,
        from_version: i32,
    ) -> StorageResult<Vec<crate::schema::LadderColumn>> {
        let guard = self.inner.lock().unwrap();
        Ok(schema
            .ladder_columns(from_version)
            .into_iter()
            .filter(|c| !column_exists(&guard.conn, &c.table, &c.column))
            .collect())
    }

    /// Replay every hop from `from_version` up without touching the ledger:
    /// the repair for an estate stamped current while a hop was skipped.
    /// After name validation and write admission, registers declarations only
    /// once the replay level succeeds. A refused or failed replay leaves the
    /// declaration view unchanged; an enclosing transaction can undo a successful
    /// replay's registration through the shared declaration undo log.
    /// Every operation the runner applies is idempotent (AddColumn and
    /// DropColumn probe first; DDL is IF NOT EXISTS), so a hop the estate
    /// already carries is a no-op and a replay that dies midway can simply
    /// run again. Evicts this storage's present-read cache at scope end on
    /// success or failure, without emitting a `TableChange`.
    pub fn replay_ladder(&self, schema: &SchemaDeclaration, from_version: i32) -> StorageResult<()> {
        let _cache_eviction = crate::caching_row_store::TransactionCacheEviction(self.cache.as_deref());
        // Validate SQL names, then the kit ID, before any hop executes or a
        // write turn is taken. Neither `InvalidIdentifier` nor
        // `ConstraintViolation` is wrapped in the `MigrationFailed` below.
        schema.validate_table_names()?;
        // DDL write: waits for another thread's open bracket (see `open`).
        let _turn = self.tx_coord.write_turn();
        let mut guard = self.inner.lock().unwrap();
        guard.require_activated("replay_ladder")?;
        // Autocommit check around the write (PERSISTENCEKIT_SPEC B-2c).
        guard.run_write(|guard| {
            // The whole replay is one transaction level (see `in_one_level`).
            // Every failure, the level's BEGIN or COMMIT included, reports
            // `MigrationFailed`.
            in_one_level(guard, |conn| {
                for hop in schema.ladder_hops(from_version) {
                    for op in &hop.operations {
                        apply_migration_operation(conn, schema, op)?;
                    }
                }
                Ok(())
            })
            .map_err(|e| StorageError::MigrationFailed {
                version: schema.version,
                reason: format!("ladder replay from {from_version}: {e}"),
            })?;
            register_table_declarations(guard, schema, true);
            Ok(())
        })
    }
}
