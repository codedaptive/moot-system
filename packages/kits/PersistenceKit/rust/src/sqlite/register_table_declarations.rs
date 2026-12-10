//! Register a schema's table declarations on `Inner`.

use super::*;

/// Register table declarations for typed reads and inventory snapshots.
///
/// `inner.schema` accumulates table declarations across all kits on this storage
/// instance. The first kit to register a table owns its declaration in
/// `inner.table_kit_ids`: that kit's subsequent declarations replace the table
/// layout so ADD/DROP COLUMN migrations update the read-time view. A different
/// kit's same-name table leaves the registered declaration unchanged. New tables
/// and name-distinct indices are merged in, preserving other kits' typed columns.
/// A successful `rename_schema_kit` moves that kit's ownership entries with its
/// ledger row. Registration publishes each committed hop's layout, then the full
/// declaration after schema application succeeds, or after a successful replay.
/// Gated writes (`open`, `migrate`, `replay_ladder` and `rename_schema_kit`)
/// record declaration and ownership changes in their level's shared undo log.
/// Snapshots include owner-matched DropTable pruning. Rollback restores layouts,
/// owners and registration identities in reverse write order only while the
/// identity and owner match what the write published, preserving later
/// `open_existing` registrations even with identical layouts. The latter takes
/// only the inner lock, not a write turn, and records no undo.
/// The first schema supplies the primary metadata; each kit's version is
/// recorded independently under its own `kit_id`.
///
/// `record_undo` is false only for `open_existing`, whose registration writes
/// nothing persistent and is deliberately not undone: rolling back an enclosing
/// transaction level leaves it in place. Every other entry passes true. Its
/// index declarations are also kept in `open_existing_indices` (first per name,
/// even a name already declared), which rollback re-declares where missing.
pub(super) fn register_table_declarations(inner: &mut Inner, schema: &SchemaDeclaration, record_undo: bool) {
    let previous = (record_undo && inner.tx_depth > 0).then(|| (
        inner.schema.clone(), inner.table_kit_ids.clone(), inner.table_registration_ids.clone(),
    ));
    if !record_undo {
        for index in &schema.indices {
            inner.open_existing_indices.entry(index.name.clone()).or_insert_with(|| index.clone());
        }
    }
    match &mut inner.schema {
        None => {
            // First call (typically from `open`): set the primary schema and owners.
            inner.schema = Some(schema.clone());
            for table in &schema.tables {
                inner.table_kit_ids.insert(table.name.clone(), schema.kit_id.clone());
                inner.table_registration_ids.insert(table.name.clone(), Arc::new(TableRegistrationIdentity));
            }
        }
        Some(existing) => {
            // Refresh tables re-declared by their owning kit, preserving the
            // registered declaration when another kit uses the same table name.
            // Track ownership for new tables independently of the primary kit.
            for table in &schema.tables {
                if let Some(registered) = existing.tables.iter_mut().find(|t| t.name == table.name) {
                    if inner.table_kit_ids.get(&table.name) == Some(&schema.kit_id) {
                        *registered = table.clone();
                        // Every accepted replacement has its own identity, even
                        // when none of the table's layout fields changed.
                        inner.table_registration_ids.insert(table.name.clone(), Arc::new(TableRegistrationIdentity));
                    }
                } else {
                    inner.table_kit_ids.insert(table.name.clone(), schema.kit_id.clone());
                    inner.table_registration_ids.insert(table.name.clone(), Arc::new(TableRegistrationIdentity));
                    existing.tables.push(table.clone());
                }
            }
            for index in &schema.indices {
                if !existing.indices.iter().any(|i| i.name == index.name) {
                    existing.indices.push(index.clone());
                }
            }
        }
    }
    // Prune after registration, within its undo snapshot: a drop only retires
    // this kit's declaration and owner when this call does not re-declare it.
    // Hop callers supply only their committed operations; replay and final
    // registration supply the full schema after their fallible work succeeds.
    if let Some(existing) = &mut inner.schema {
        let dropped: Vec<String> = schema
            .migrations
            .iter()
            .flat_map(|m| m.operations.iter())
            .filter_map(|op| match op {
                crate::schema::SchemaOperation::DropTable { name }
                    if !schema.tables.iter().any(|t| &t.name == name)
                        && inner.table_kit_ids.get(name) == Some(&schema.kit_id) => Some(name.clone()),
                _ => None,
            })
            .collect();
        if !dropped.is_empty() {
            existing.tables.retain(|t| !dropped.contains(&t.name));
            inner.table_kit_ids.retain(|name, _| !dropped.contains(name));
            inner.table_registration_ids.retain(|name, _| !dropped.contains(name));
        }
    }
    if let Some((prev_schema, prev_owners, prev_identities)) = previous {
        inner.table_declaration_undos.push(TableDeclarationUndo::Declarations {
            prev_schema,
            prev_owners,
            prev_identities,
            written_schema: inner.schema.as_ref().expect("registration sets a schema").clone(),
            written_owners: inner.table_kit_ids.clone(),
            written_identities: inner.table_registration_ids.clone(),
        });
    }
}
