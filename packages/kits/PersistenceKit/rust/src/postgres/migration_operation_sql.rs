//! `migration_operation_sql`: the statements one declared migration operation issues.

use super::*;

/// Whether `table` declares `name` as a `Text` column, stored or generated.
pub(super) fn is_text_key_column(table: &TableDeclaration, name: &str) -> bool {
    table.columns.iter().any(|c| c.name == name && matches!(c.column_type, ColumnType::Text))
        || table
            .generated_columns
            .iter()
            .any(|g| g.name == name && matches!(g.column_type, ColumnType::Text))
}

/// The statements one declared migration operation issues on PostgreSQL, in
/// order. Pure, so a unit test reads it without a server; `apply_schema` runs
/// them inside the hop's transaction. The shared fixture
/// `Tests/Conformance/postgres_migration_sql.tsv` pins this text.
/// - CreateTable: the shared reject-mutation function (idempotent), CREATE
///   TABLE IF NOT EXISTS, and the append-only triggers.
/// - DropTable / DropIndex: IF EXISTS. AddIndex: IF NOT EXISTS.
/// - AddColumn: ADD COLUMN IF NOT EXISTS, DropColumn: DROP COLUMN IF EXISTS,
///   so both are idempotent (SPEC I-7b): the fresh-store path creates every
///   table at its latest layout, then replays the ladder.
/// - RenameColumn: a plain RENAME COLUMN, as on SQLite.
/// - Custom: the `postgresql` text when present, nothing otherwise.
/// - RebuildTable: PostgreSQL alters a constraint in place, so the rebuild
///   is `ALTER COLUMN ... SET NOT NULL` for every declared non-nullable
///   column (idempotent when the column already is). A table the schema does
///   not declare is refused, as on SQLite.
pub(super) fn migration_operation_sql(
    op: &crate::schema::SchemaOperation,
    schema: &SchemaDeclaration,
) -> StorageResult<Vec<String>> {
    use crate::schema::SchemaOperation as Op;
    Ok(match op {
        Op::CreateTable(decl) => {
            let mut statements = vec![REJECT_MUTATION_FN.to_string(), create_table_sql(decl)];
            statements.extend(append_only_trigger_statements(decl));
            statements
        }
        Op::DropTable { name } => vec![format!("DROP TABLE IF EXISTS {}", quote_identifier(name))],
        Op::AddColumn { table, column } => vec![format!(
            "ALTER TABLE {} ADD COLUMN IF NOT EXISTS {}",
            quote_identifier(table),
            column_sql(column)
        )],
        Op::DropColumn { table, column_name } => vec![format!(
            "ALTER TABLE {} DROP COLUMN IF EXISTS {}",
            quote_identifier(table),
            quote_identifier(column_name)
        )],
        Op::RenameColumn { table, from, to } => vec![format!(
            "ALTER TABLE {} RENAME COLUMN {} TO {}",
            quote_identifier(table),
            quote_identifier(from),
            quote_identifier(to)
        )],
        Op::AddIndex(decl) => vec![create_index_sql(decl, schema)?],
        Op::DropIndex { name } => vec![format!("DROP INDEX IF EXISTS {}", quote_identifier(name))],
        Op::Custom { postgresql, .. } => postgresql.iter().cloned().collect(),
        Op::RebuildTable { name } => {
            let declared = schema
                .tables
                .iter()
                .find(|t| &t.name == name)
                .ok_or_else(|| StorageError::InvalidQuery {
                    detail: format!("rebuildTable: table {name} is not declared"),
                })?;
            let table = quote_identifier(name);
            declared
                .columns
                .iter()
                .filter(|c| !c.nullable)
                .map(|c| {
                    format!("ALTER TABLE {table} ALTER COLUMN {} SET NOT NULL", quote_identifier(&c.name))
                })
                .collect()
        }
    })
}
