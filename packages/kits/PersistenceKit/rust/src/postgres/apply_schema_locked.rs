//! `apply_schema_locked`: bookkeeping, audit DDL, tables, the migration ladder and indices.
//! Over 150 lines: one function whose steps run in a fixed order on one connection, kept whole.

use super::*;

/// Open or migrate the estate to `schema` (SPEC I-7). Creates bookkeeping and
/// audit objects, checks for a ladder hole, then creates every declared table
/// (IF NOT EXISTS, so an existing table keeps its layout) inside the first
/// pending hop, or directly when none is pending (S-88). Runs the declared
/// ladder when the kit's stored version is below the declared one, registering
/// each committed hop's resulting layout (S-89). Then creates every declared
/// index (IF NOT EXISTS) and merges the full declaration on success.
/// An audit table in the packed layout (SPEC B-10, ruling R-35) is probed
/// first: every declaration but `audit_layout_ladder` is refused with the
/// fix-it before any audit DDL runs; for that ladder the audit DDL is skipped
/// and its hop converts the table. The hop rule follows the SQLite runners.
/// - A stored version inside the ladder's range with no hop starting at it is
///   a hole and is refused after bookkeeping and audit DDL but before any user
///   table or trigger changes (`ladder_has_hole`).
/// - Each pending hop (`from_version >= stored`, `to_version <= declared`, in
///   `from_version` order) is one transaction on this connection: its
///   operations (`migration_operation_sql`), then the version keys. Every
///   statement's error returns before COMMIT, so no hop commits after a failed
///   statement (the B-2c rule). A failed hop rolls back and reports
///   `MigrationFailed` for its target version; earlier hops stay committed.
/// - When the ladder ends below the declared version (or there is none), the
///   declared version is recorded, as both SQLite runners do.
/// - Declared indices run after the ladder on every successful open, so an
///   index may name a column a hop adds; created first, it would fail the open
///   with `column ... does not exist`. A stored version at or above the declared
///   one runs no hop and records nothing, but still creates a missing index.
///
/// The caller (`apply_schema`) holds the estate-open advisory lock for the
/// whole application.
pub(super) fn apply_schema_locked(
    conn: &mut PooledClient,
    schema_store: &Mutex<SharedSchema>,
    schema: &SchemaDeclaration,
) -> StorageResult<()> {
    let client = conn.get_mut();
    let batch = |c: &mut Client, sql: &str| {
        c.batch_execute(sql)
            .map_err(|e| StorageError::BackendError {
                underlying: format!("ddl: {}", pg_err_text(&e)),
            })
    };
    batch(client, META_TABLE)?;
    // A packed-layout audit table (ruling R-35) is probed before any audit DDL
    // runs, so a refused open leaves it exactly as it was. It has none of the
    // split HLC columns the indexes below name. Only the audit-layout ladder
    // may open it, and its hop adds `reason` if absent and creates those
    // indexes after converting the table.
    let packed_layout = !client
        .query(AUDIT_PACKED_LAYOUT_PROBE, &[])
        .map_err(|e| StorageError::BackendError {
            underlying: format!("audit layout probe: {}", pg_err_text(&e)),
        })?
        .is_empty();
    if packed_layout {
        if schema.kit_id != AUDIT_LAYOUT_KIT_ID {
            return Err(audit_packed_layout_refusal());
        }
    } else {
        batch(client, AUDIT_TABLE)?;
        // Estates made before `reason` and the lattice qid columns lack them;
        // ADD COLUMN IF NOT EXISTS leaves a table that has them unchanged. Never
        // run on the packed layout: its hop renames before_qid/after_qid to these
        // names and would fail if they already existed.
        batch(client, r#"ALTER TABLE "_storagekit_audit" ADD COLUMN IF NOT EXISTS "reason" TEXT"#)?;
        batch(
            client,
            r#"ALTER TABLE "_storagekit_audit" ADD COLUMN IF NOT EXISTS "before_lattice_qid" BIGINT;
ALTER TABLE "_storagekit_audit" ADD COLUMN IF NOT EXISTS "after_lattice_qid" BIGINT NOT NULL DEFAULT 0"#,
        )?;
        batch(client, AUDIT_DROP_PACKED_INDEX)?;
        batch(client, AUDIT_INDEX)?;
        batch(client, AUDIT_CHRONO_INDEX)?;
    }
    batch(client, BLOB_TABLE)?;
    batch(client, REJECT_MUTATION_FN)?;
    let kit_key = format!("schema_version:{}", schema.kit_id);
    let current = read_meta_version(client, &kit_key)?;
    if current < schema.version && schema.ladder_has_hole(current) {
        return Err(schema.ladder_hole_error(current));
    }
    let create_tables = |client: &mut Client| -> StorageResult<()> {
        for table in &schema.tables {
            batch(client, &create_table_sql(table))?;
            for stmt in append_only_trigger_statements(table) {
                batch(client, &stmt)?;
            }
        }
        Ok(())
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
        create_tables(client)?;
    } else {
        // Registered layouts seed the fold unchanged. Unregistered tables are
        // seeded inside the first hop after CREATE IF NOT EXISTS, restricted to
        // physical columns: an older table may exist on disk in a fresh instance.
        let tables = schema_store.lock().unwrap().schema.as_ref()
            .map(|s| s.tables.clone()).unwrap_or_default();
        let mut committed = SchemaDeclaration::new(schema.kit_id.clone(), current, tables);
        for (position, migration) in pending.into_iter().enumerate() {
            batch(client, "BEGIN").map_err(|e| StorageError::MigrationFailed {
                version: migration.to_version,
                reason: e.to_string(),
            })?;
            let hop = (|| -> StorageResult<()> {
                // Creation belongs to the first hop, not to autocommit, so a
                // failure of that hop removes the new tables and triggers too.
                if position == 0 {
                    create_tables(client)?;
                    for table in &schema.tables {
                        if committed.tables.iter().any(|t| t.name == table.name) { continue; }
                        // Resolve the quoted name on the migration connection's
                        // search path, including generated but not dropped columns.
                        let rows = client.query(
                            "SELECT attname::text FROM pg_attribute WHERE attrelid = to_regclass($1) AND attnum > 0 AND NOT attisdropped",
                            &[&quote_identifier(&table.name)],
                        ).map_err(|e| map_pg_err(e, &table.name))?;
                        let present: std::collections::BTreeSet<String> = rows.iter()
                            .map(|row| row.get(0)).collect();
                        let mut seeded = table.clone();
                        seeded.columns.retain(|c| present.contains(&c.name));
                        seeded.generated_columns.retain(|c| present.contains(&c.name));
                        committed.tables.push(seeded);
                    }
                }
                for op in &migration.operations {
                    for sql in migration_operation_sql(op, schema)? {
                        batch(client, &sql)?;
                    }
                }
                record_kit_version(client, &schema.kit_id, migration.to_version)?;
                batch(client, "COMMIT")
            })();
            if let Err(e) = hop {
                // A ROLLBACK that fails leaves the session in an unknown state:
                // discard the connection rather than return it to the pool, as
                // `transaction` does.
                if client.batch_execute("ROLLBACK").is_err() {
                    conn.discard_in_place();
                }
                return Err(StorageError::MigrationFailed {
                    version: migration.to_version,
                    reason: e.to_string(),
                });
            }
            crate::schema::fold_migration_declarations(&mut committed.tables, &migration.operations);
            committed.version = migration.to_version;
            // Only this committed hop may prune the registered tables; the
            // target's ladder can include a later, uncommitted DropTable.
            committed.migrations = vec![migration.clone()];
            let mut registered = schema_store.lock().unwrap();
            if registered.schema.is_none() {
                // On a nil start the registration takes the target's kit id,
                // version, indices and migrations, with tables replaced by the
                // layouts committed so far. merge_declarations would instead
                // store this hop's metadata.
                let mut declaration = schema.clone();
                declaration.tables = committed.tables.clone();
                registered.schema = Some(declaration);
            } else {
                // Keep the first declaration's metadata on a non-nil start.
                merge_declarations(&mut registered.schema, &committed);
            }
        }
    }
    if current < schema.version {
        if read_meta_version(client, &kit_key)? < schema.version {
            record_kit_version(client, &schema.kit_id, schema.version)?;
        }
    }

    // Declared indices come after the ladder, not before it. An index, or its
    // partial-index predicate, may name a column that a ladder hop adds; on an
    // estate below that hop the column does not exist yet, and creating the
    // index first fails the open with `column ... does not exist`. This pass
    // runs on every successful exit, including when the stored version is
    // already current, so an index declared on such an estate is created on
    // that reopen.
    for index in &schema.indices {
        batch(client, &create_index_sql(index, schema)?)?;
    }
    merge_declarations(&mut schema_store.lock().unwrap().schema, schema);
    Ok(())
}
