//! `SchemaDeclaration::validate_table_names`: the identifier and kit-ID check every backend runs first.

use super::{validate_kit_id, IndexDeclaration, SchemaDeclaration, SchemaOperation, TableDeclaration};

impl SchemaDeclaration {
    /// Refuse the declaration if any SQL identifier it carries is invalid
    /// (R-85, SPEC I-21), then validate its kit ID (S-115). The SQL walk covers
    /// every table name, column name and index name, in the tables, the indices
    /// and every migration operation. The name says "table names" but the check
    /// covers all of them; the symbol is public and is not renamed (R-81).
    /// Every backend calls this FIRST at `open`, `open_existing`, `migrate` and
    /// (SQLite) `replay_ladder`, before any SQL runs and before any state is
    /// merged. An identifier or kit-ID refusal therefore creates no table,
    /// moves no stored schema version and leaves declarations and rows unchanged.
    /// A later refusal or first-hop failure preserves registered declarations;
    /// each committed hop publishes its resulting layout. Registration wrappers
    /// retain their success-or-failure present-read cache eviction.
    /// `replay_ladder` checks the whole declaration up front, so a bad name in
    /// a later hop refuses the replay before an earlier hop's SQL runs.
    ///
    /// Checked in this order, stopping at the first failing name (that name
    /// is the error payload, unwrapped as `InvalidIdentifier`, never wrapped
    /// in `MigrationFailed`):
    /// 1. every table in declaration order: its name, then its column names,
    ///    its generated columns (name, then every column the expression
    ///    reads), its primary-key columns and its unique-constraint columns;
    /// 2. every index in declaration order: its name, its table, then each
    ///    column it lists;
    /// 3. every migration in array order, every operation in array order:
    ///    `CreateTable` as a table declaration, `DropTable` and `RebuildTable`
    ///    their `name`, `AddColumn` its `table` and column name, `DropColumn`
    ///    its `table` and `column_name`, `RenameColumn` its `table`, `from` and
    ///    `to`, `AddIndex` as an index declaration, `DropIndex` its `name`.
    ///    `Custom` is opaque SQL the declaring kit owns and is skipped.
    ///
    /// Only after the complete SQL walk passes is `kit_id` checked: it must be
    /// non-empty and contain only bytes 0x21..=0x7e, or `ConstraintViolation`
    /// is returned. Punctuation is valid; no normalization or trimming occurs.
    ///
    /// Why every one is checked here and not only where it is quoted: quoting
    /// (`quote_identifier`) makes a name safe to embed, but a name outside the
    /// rule still reaches derived names (`trg_<table>_*` triggers), layout
    /// hashing and every tool that prints the schema. The row, predicate and
    /// dataset paths also re-validate the table name (and the column names they
    /// interpolate) at the point they build their SQL.
    pub fn validate_table_names(&self) -> crate::error::StorageResult<()> {
        use crate::error::validate_sql_identifier;
        for table in &self.tables {
            Self::validate_table_identifiers(table)?;
        }
        for index in &self.indices {
            Self::validate_index_identifiers(index)?;
        }
        for migration in &self.migrations {
            for operation in &migration.operations {
                match operation {
                    SchemaOperation::CreateTable(declaration) => {
                        Self::validate_table_identifiers(declaration)?;
                    }
                    SchemaOperation::DropTable { name }
                    | SchemaOperation::RebuildTable { name } => {
                        validate_sql_identifier(name)?;
                    }
                    SchemaOperation::AddColumn { table, column } => {
                        validate_sql_identifier(table)?;
                        validate_sql_identifier(&column.name)?;
                    }
                    SchemaOperation::DropColumn { table, column_name } => {
                        validate_sql_identifier(table)?;
                        validate_sql_identifier(column_name)?;
                    }
                    SchemaOperation::RenameColumn { table, from, to } => {
                        validate_sql_identifier(table)?;
                        validate_sql_identifier(from)?;
                        validate_sql_identifier(to)?;
                    }
                    SchemaOperation::AddIndex(index) => {
                        Self::validate_index_identifiers(index)?;
                    }
                    SchemaOperation::DropIndex { name } => {
                        validate_sql_identifier(name)?;
                    }
                    // Opaque SQL the declaring kit owns: no name to read.
                    SchemaOperation::Custom { .. } => {}
                }
            }
        }
        validate_kit_id(&self.kit_id)
    }

    /// A table's own name and every column name its declaration spells out,
    /// including the columns a key, a unique constraint or a generated
    /// expression refers to: each of those is interpolated into the DDL.
    fn validate_table_identifiers(table: &TableDeclaration) -> crate::error::StorageResult<()> {
        use crate::error::validate_sql_identifier;
        validate_sql_identifier(&table.name)?;
        for column in &table.columns {
            validate_sql_identifier(&column.name)?;
        }
        for generated in &table.generated_columns {
            validate_sql_identifier(&generated.name)?;
            generated.expression.validate_column_references()?;
        }
        for column in &table.primary_key {
            validate_sql_identifier(column)?;
        }
        for constraint in &table.unique_constraints {
            for column in constraint {
                validate_sql_identifier(column)?;
            }
        }
        Ok(())
    }

    /// An index's name, the table it sits on, and every column it lists.
    fn validate_index_identifiers(index: &IndexDeclaration) -> crate::error::StorageResult<()> {
        use crate::error::validate_sql_identifier;
        validate_sql_identifier(&index.name)?;
        validate_sql_identifier(&index.table)?;
        for column in &index.columns {
            validate_sql_identifier(column)?;
        }
        Ok(())
    }
}
