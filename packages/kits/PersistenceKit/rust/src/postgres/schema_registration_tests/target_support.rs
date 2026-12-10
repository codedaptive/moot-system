//! The nil-start target declaration and its two ladders, shared by the schema-registration tests.

use crate::schema::{
    ColumnDeclaration, IndexDeclaration, Migration, SchemaDeclaration, SchemaOperation, TableDeclaration,
};
use crate::TypedValue;

/// The kit whose nil-start open the tests run.
pub(super) const KIT: &str = "NilStartKit";
/// The table the ladder adds columns to.
pub(super) const TABLE: &str = "records";
/// The one index the target declares. It names `label`, which the first hop's
/// layout already has.
const LABEL_INDEX: &str = "records_label_idx";
/// A statement that fails in the 2 -> 3 hop: the column does not exist, so the
/// hop rolls back after its earlier AddColumn statements ran.
const FAILING_POSTGRES: &str = "INSERT INTO \"records\" (\"no_such_column\") VALUES (1)";

/// The target's `records` declaration at version 3: the id and label of the
/// first layout, `note` from hop 1 -> 2, and `score` and `tag` from hop 2 -> 3.
fn records_table() -> TableDeclaration {
    TableDeclaration::new(
        TABLE,
        vec![
            ColumnDeclaration::uuid("id"),
            ColumnDeclaration::text("label"),
            ColumnDeclaration::text("note").nullable(),
            ColumnDeclaration::int("score").with_default(TypedValue::Int(0)),
            ColumnDeclaration::text("tag"),
        ],
        vec!["id".to_string()],
    )
}

/// The target's index on `label`.
pub(super) fn label_index() -> IndexDeclaration {
    IndexDeclaration::new(LABEL_INDEX, TABLE, vec!["label".to_string()])
}

/// Hop 1 -> 2 adds the nullable `note` column.
fn add_note() -> SchemaOperation {
    SchemaOperation::AddColumn {
        table: TABLE.to_string(),
        column: ColumnDeclaration::text("note").nullable(),
    }
}

/// Hop 2 -> 3 adds `score`, defaulting to 0.
fn add_score() -> SchemaOperation {
    SchemaOperation::AddColumn {
        table: TABLE.to_string(),
        column: ColumnDeclaration::int("score").with_default(TypedValue::Int(0)),
    }
}

/// Hop 2 -> 3 adds `tag`, which has no default and is NOT NULL.
fn add_tag() -> SchemaOperation {
    SchemaOperation::AddColumn {
        table: TABLE.to_string(),
        column: ColumnDeclaration::text("tag"),
    }
}

/// The 1 -> 2 hop of both ladders.
fn hop_one_to_two() -> Migration {
    Migration { from_version: 1, to_version: 2, operations: vec![add_note()] }
}

/// The 2 -> 3 hop of the successful ladder: both columns, then it commits.
fn hop_two_to_three() -> Migration {
    Migration { from_version: 2, to_version: 3, operations: vec![add_score(), add_tag()] }
}

/// The 2 -> 3 hop of the failing ladder: the same columns, then a statement that
/// fails, so the hop rolls back and its columns with it.
fn failing_hop_two_to_three() -> Migration {
    Migration {
        from_version: 2,
        to_version: 3,
        operations: vec![
            add_score(),
            add_tag(),
            SchemaOperation::Custom { sqlite: None, postgresql: Some(FAILING_POSTGRES.to_string()) },
        ],
    }
}

/// The full ladder of the successful target: both hops commit.
pub(super) fn successful_ladder() -> Vec<Migration> {
    vec![hop_one_to_two(), hop_two_to_three()]
}

/// The full ladder of the failing target: the second hop fails.
pub(super) fn failing_ladder() -> Vec<Migration> {
    vec![hop_one_to_two(), failing_hop_two_to_three()]
}

/// A version 3 target for `KIT` with one table, one index, and `migrations`.
fn target(migrations: Vec<Migration>) -> SchemaDeclaration {
    SchemaDeclaration::new(KIT, 3, vec![records_table()])
        .with_indices(vec![label_index()])
        .with_migrations(migrations)
}

/// The target whose ladder commits both hops.
pub(super) fn successful_target() -> SchemaDeclaration {
    target(successful_ladder())
}

/// The target whose ladder fails in its second hop.
pub(super) fn failing_target() -> SchemaDeclaration {
    target(failing_ladder())
}
