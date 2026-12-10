//! Over 150 lines: `apply_schema`, one function that reads in one pass.

use super::*;

/// Apply the full schema (idempotent CREATE-IF-NOT-EXISTS) and record the
/// version. Shared by `open` and `migrate`. Bookkeeping and audit DDL precede
/// the hole check. User tables and append-only triggers are created inside the
/// first pending hop, or directly when no hop is pending (S-88). Each committed
/// hop registers its resulting layout (S-89); after the version stamp and
/// declared indices succeed, registration publishes the full declaration.
pub(super) fn apply_schema(inner: &mut Inner, schema: &SchemaDeclaration) -> StorageResult<()> {
    // Earlier Rust builds wrote the audit table with long column names; every
    // audit step below names the short ones. Convert first, in one transaction,
    // so a failure leaves the old table as it was and refuses the open or migrate.
    in_one_level(inner, convert_long_name_audit)?;
    let conn = &inner.conn;
    let exec = |sql: &str| {
        conn.execute_batch(sql)
            .map_err(|e| StorageError::BackendError {
                underlying: format!("ddl: {e}"),
            })
    };
    exec(MIGRATIONS_TABLE)?;
    normalize_legacy_migration_timestamps(conn)?;
    exec(AUDIT_TABLE)?;
    // Estates created before the reason column need it added: CREATE TABLE IF
    // NOT EXISTS does not add columns. Add it only when absent; a failed probe
    // or ALTER refuses the open or migrate.
    if !audit_column_exists(conn, "reason")? {
        exec(r#"ALTER TABLE "_storagekit_audit" ADD COLUMN "reason" TEXT"#)?;
    }
    // CREATE TABLE IF NOT EXISTS leaves existing audit layouts untouched.
    // Add the HLC components before creating indices that name them: with DQS
    // off, an absent column is an error. ADD COLUMN also resolves any stored
    // index SQL naming these columns, so ALTER and VACUUM can reparse it.
    // A duplicate column on a current estate is expected, so a failed ALTER
    // here is not an error.
    let mut added_hlc_columns = false;
    for column in ["physical_time", "logical_count", "node_id"] {
        if exec(&format!(
            r#"ALTER TABLE "_storagekit_audit" ADD COLUMN "{column}" INTEGER NOT NULL DEFAULT 0"#
        )).is_ok() {
            added_hlc_columns = true;
        }
    }
    if added_hlc_columns {
        // An index installed while these names resolved as DQS literals holds
        // literal entries, not the added columns' defaults. The backfill's
        // WHERE could use that index and miss every row. Rebuild both chrono
        // indices after backfill, only when extending the audit layout.
        exec(r#"
            DROP INDEX IF EXISTS "_storagekit_audit_row_chrono";
            DROP INDEX IF EXISTS "_storagekit_audit_chrono";
        "#)?;
    }
    // No existence guard gates this ordinary-open backfill: a stale chronological
    // index can hide eligible rows. The explicit repair below bypasses indexes for
    // both its eligibility count and UPDATE, and checks the stored index entries.
    exec(&format!(
        r#"UPDATE "_storagekit_audit" {AUDIT_BACKFILL_FULL_HLC_SET}
WHERE "physical_time" = 0 AND "hlc" != 0"#
    ))?;
    exec(AUDIT_DROP_PACKED_INDEXES)?;
    exec(AUDIT_INDEX)?;
    exec(AUDIT_CHRONO_INDEX)?;
    exec(BLOB_TABLE)?;
    // The ledger DDL above has run, so only "no row for the kit" is version
    // 0. A non-integer stored version or a failed read refuses the open
    // before any user DDL, rather than replaying the ladder over the row.
    let current_version = |conn: &rusqlite::Connection| -> StorageResult<i32> {
        Ok(sqlite_ledger_row_version(conn, &schema.kit_id)?.unwrap_or(0))
    };
    let current = current_version(conn)?;
    // Bookkeeping and audit DDL are ready, but no user table or trigger has
    // changed. A stored version inside the ladder without its next hop must
    // be refused here, before user DDL can leave skipped objects behind.
    if current < schema.version && schema.ladder_has_hole(current) {
        return Err(schema.ladder_hole_error(current));
    }
    let create_tables = |conn: &rusqlite::Connection| -> StorageResult<()> {
        for table in &schema.tables {
            conn.execute_batch(&create_table_sql(table))
                .map_err(|e| StorageError::BackendError {
                    underlying: format!("ddl: {e}"),
                })?;
            for trigger in append_only_triggers(table) {
                conn.execute_batch(&trigger)
                    .map_err(|e| StorageError::BackendError {
                        underlying: format!("ddl: {e}"),
                    })?;
            }
        }
        Ok(())
    };

    // Execute pending declared migration steps (`SchemaDeclaration.migrations`):
    // dropTable and addColumn retirements run here.
    let record_version = |conn: &rusqlite::Connection, version: i32| -> StorageResult<()> {
        conn.execute(
            r#"INSERT INTO "_storagekit_migrations" ("kit_id", "version", "applied_at") VALUES (?, ?, ?)
               ON CONFLICT("kit_id") DO UPDATE SET "version" = excluded.version, "applied_at" = excluded.applied_at"#,
            params_from_iter(vec![
                SqlValue::Text(schema.kit_id.clone()),
                SqlValue::Integer(version as i64),
                SqlValue::Text(format_iso8601(chrono::Utc::now().timestamp_millis())),
            ]),
        )
        .map_err(|e| StorageError::BackendError {
            underlying: format!("record version: {e}"),
        })
        .map(|_| ())
    };
    let mut pending: Vec<&crate::schema::Migration> = if current < schema.version {
        schema
            .migrations
            .iter()
            .filter(|m| m.from_version >= current && m.to_version <= schema.version)
            .collect()
    } else {
        Vec::new()
    };
    pending.sort_by_key(|m| m.from_version);
    if pending.is_empty() {
        create_tables(&inner.conn)?;
    } else {
        // Registered layouts seed the fold unchanged. Unregistered tables are
        // seeded inside the first hop after CREATE IF NOT EXISTS, restricted to
        // physical columns: an older table may exist on disk in a fresh instance.
        let tables = inner.schema.as_ref().map(|s| s.tables.clone()).unwrap_or_default();
        let mut committed = SchemaDeclaration::new(schema.kit_id.clone(), current, tables);
        // One transaction level per hop: its own BEGIN..COMMIT, or a
        // SAVEPOINT inside the calling thread's open bracket. The first level
        // also owns table creation, so its failure leaves no new user table.
        for (position, migration) in pending.into_iter().enumerate() {
            // A failed hop reports `MigrationFailed` for its target version.
            in_one_level(inner, |conn| {
                if position == 0 {
                    create_tables(conn)?;
                    for table in &schema.tables {
                        if committed.tables.iter().any(|t| t.name == table.name) { continue; }
                        // table_xinfo includes generated columns, so a newly
                        // created table retains its complete declared layout.
                        let mut probe = conn.prepare(&format!("PRAGMA table_xinfo({})", quote_identifier(&table.name)))
                            .map_err(|e| map_sql_err(e, &table.name))?;
                        let names = probe.query_map([], |row| row.get::<_, String>(1))
                            .map_err(|e| map_sql_err(e, &table.name))?;
                        let present = names.collect::<rusqlite::Result<std::collections::BTreeSet<_>>>()
                            .map_err(|e| map_sql_err(e, &table.name))?;
                        let mut seeded = table.clone();
                        seeded.columns.retain(|c| present.contains(&c.name));
                        seeded.generated_columns.retain(|c| present.contains(&c.name));
                        committed.tables.push(seeded);
                    }
                }
                for op in &migration.operations {
                    apply_migration_operation(conn, schema, op)?;
                }
                record_version(conn, migration.to_version)
            })
            .map_err(|e| match e {
                StorageError::MigrationFailed { .. } => e,
                other => StorageError::MigrationFailed {
                    version: migration.to_version,
                    reason: other.to_string(),
                },
            })?;
            crate::schema::fold_migration_declarations(&mut committed.tables, &migration.operations);
            committed.version = migration.to_version;
            // Only this committed hop may prune tables owned by this kit and
            // absent from its folded declaration; a later hop has not run yet.
            committed.migrations = vec![migration.clone()];
            register_table_declarations(inner, &committed, true);
        }
    }
    if current < schema.version {
        let final_version = current_version(&inner.conn)?;
        if final_version < schema.version {
            record_version(&inner.conn, schema.version)?;
        }
    }

    // Declared indices come after the ladder, not before it. An index, or its
    // partial-index predicate, may name a column that a ladder hop adds; on an
    // estate below that hop the column does not exist yet. Both SQLite (with
    // DQS off) and PostgreSQL reject an index naming an absent column. This pass
    // also runs when the ladder did nothing, so an index declared on an estate
    // already at the current version is created on that reopen.
    for index in &schema.indices {
        inner
            .conn
            .execute_batch(&create_index_sql(index)?)
            .map_err(|e| StorageError::BackendError {
                underlying: format!("ddl: {e}"),
            })?;
    }

    // Publish the full declaration after all fallible work succeeds. The helper
    // snapshots before merging and pruning, so an enclosing rollback restores
    // dropped declarations and their owners as well as refreshed layouts.
    register_table_declarations(inner, schema, true);
    Ok(())
}
