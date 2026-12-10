//! registry_table_declaration: the schema declaration of the snapshot registry table.

use super::SNAPSHOT_REGISTRY_TABLE;
use crate::schema::{ColumnDeclaration, TableDeclaration};

/// The schema declaration of the snapshot registry table.
/// Kits include it in their SchemaDeclaration.tables array.
pub fn registry_table_declaration() -> TableDeclaration {
    TableDeclaration::new(
        SNAPSHOT_REGISTRY_TABLE,
        vec![
            ColumnDeclaration::text("snapshot_id"),
            ColumnDeclaration::hlc("hlc"),
            ColumnDeclaration::text("label").nullable(),
            ColumnDeclaration::timestamp("created_at"),
        ],
        vec!["snapshot_id".to_string()],
    )
}
