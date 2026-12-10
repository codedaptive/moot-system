//! apply_migrations_inner: run a schema's pending migration hops against the in-memory state.

use super::apply_operation::apply_operation;
use super::state::State;
use super::table::Table;
use crate::error::StorageResult;
use crate::schema::SchemaDeclaration;

/// Run `schema`'s pending hops against `state` (SPEC I-7, I-7a, S-59).
///
/// A ladder hole is refused before any state changes, so the refusal has
/// nothing to restore. Declared tables that do not exist are created before
/// the first pending hop. When the call's first pending hop fails, the state
/// it held at entry is restored, so the tables this call created go with the
/// hop. When a later hop fails, the state from that hop's start is restored
/// and the earlier hops of the call keep their resulting layouts (S-89).
/// Each restore holds whether or not the caller catches the error inside a
/// transaction and commits.
pub(super) fn apply_migrations_inner(state: &mut State, schema: &SchemaDeclaration) -> StorageResult<()> {
    // Per-kit version is the source of truth for the migration gate.
    // The global `schema_version` is updated in parallel so the no-arg
    // `current_schema_version()` still returns a sensible value (the max
    // across all kits that have opened on this storage instance). The
    // callers (`open`, `migrate`) have already made the ledger present.
    let kit_current = state.kit_version(&schema.kit_id);
    // Refused before any state change, as the SQL runners refuse it before
    // any user-table DDL.
    if schema.ladder_has_hole(kit_current) {
        return Err(schema.ladder_hole_error(kit_current));
    }
    let mut pending: Vec<_> = schema
        .migrations
        .iter()
        .filter(|m| m.from_version >= kit_current && m.to_version <= schema.version)
        .cloned()
        .collect();
    pending.sort_by_key(|m| m.from_version);
    // The restore point for a failure of the first pending hop: the state at
    // entry, taken before the declared tables are created. It is taken only
    // when a hop will run: without one, nothing after the table creation can
    // fail, and the clone copies every row of every table.
    let mut entry_restore_point = if pending.is_empty() { None } else { Some(state.clone()) };
    // Create tables that don't exist yet.
    for table in &schema.tables {
        state
            .tables
            .entry(table.name.clone())
            .or_insert_with(|| Table::new(table.clone()));
    }
    for migration in pending {
        // The first hop restores the entry state; each later hop restores its
        // own start, which keeps the hops of this call that completed.
        let restore_point = match entry_restore_point.take() {
            Some(entry) => entry,
            None => state.clone(),
        };
        for op in migration.operations {
            if let Err(error) = apply_operation(state, op, migration.to_version) {
                *state = restore_point;
                return Err(error);
            }
        }
        state.ledger_mut().insert(schema.kit_id.clone(), migration.to_version);
        state.schema_version = std::cmp::max(state.schema_version, migration.to_version);
    }
    if state.kit_version(&schema.kit_id) < schema.version {
        state.ledger_mut().insert(schema.kit_id.clone(), schema.version);
        state.schema_version = std::cmp::max(state.schema_version, schema.version);
    }
    Ok(())
}
