//! register_declared_indexes: register a schema's declared indexes on the in-memory tables.

use super::state::State;

/// Register every index `indices` declares whose table exists in `state`;
/// an index on an absent table is skipped. `open` and `migrate` call it after
/// a successful ladder, including an `open` that skips the ladder because the
/// kit is already at the declared version, so an index declared after the
/// table was created is still registered.
pub(super) fn register_declared_indexes(state: &mut State, indices: &[crate::schema::IndexDeclaration]) {
    for index in indices {
        if let Some(table) = state.tables.get_mut(&index.table) {
            table.register_index(&index.name, &index.columns);
        }
    }
}
