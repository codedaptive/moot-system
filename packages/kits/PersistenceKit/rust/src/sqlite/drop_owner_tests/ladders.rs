//! The schema declarations and migration ladders the drop-owner checks open, migrate and replay.

use super::*;
use super::support::{shared_notes, CREATE_SQLITE, DROPPING_KIT, FAILING_SQLITE, OWNER_KIT, REPLAY_FAILING_SQLITE, TABLE};

/// The owner at version 1, with `shared_notes` as declared and no hops.
pub(super) fn owner_layout() -> SchemaDeclaration {
    SchemaDeclaration::new(OWNER_KIT, 1, vec![shared_notes()])
}

/// The dropping kit's ladder to version 3. Its 1 -> 2 hop drops `shared_notes`,
/// then recreates it with raw DDL. Its 2 -> 3 hop fails. The kit declares no
/// table of its own.
pub(super) fn dropping_then_failing_ladder() -> SchemaDeclaration {
    SchemaDeclaration::new(DROPPING_KIT, 3, vec![]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![
                SchemaOperation::DropTable { name: TABLE.to_string() },
                SchemaOperation::Custom { sqlite: Some(CREATE_SQLITE.to_string()), postgresql: None },
            ],
        },
        Migration {
            from_version: 2,
            to_version: 3,
            operations: vec![SchemaOperation::Custom {
                sqlite: Some(FAILING_SQLITE.to_string()),
                postgresql: None,
            }],
        },
    ])
}

/// The dropping kit at version 2, with its historical 1 -> 2 DropTable in the
/// declaration. Its stored version already reaches 2, so the open runs no hop.
pub(super) fn dropping_kit_with_historical_drop() -> SchemaDeclaration {
    SchemaDeclaration::new(DROPPING_KIT, 2, vec![]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![SchemaOperation::DropTable { name: TABLE.to_string() }],
        },
    ])
}

/// The owner at version 2, dropping its own `shared_notes` in its 1 -> 2 hop.
pub(super) fn owner_drops_its_table() -> SchemaDeclaration {
    SchemaDeclaration::new(OWNER_KIT, 2, vec![]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![SchemaOperation::DropTable { name: TABLE.to_string() }],
        },
    ])
}

/// The owner at version 2. Its 1 -> 2 hop drops `shared_notes` and creates it
/// again, and its target declaration names the table with the same layout.
pub(super) fn owner_drops_and_recreates_its_table() -> SchemaDeclaration {
    SchemaDeclaration::new(OWNER_KIT, 2, vec![shared_notes()]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![
                SchemaOperation::DropTable { name: TABLE.to_string() },
                SchemaOperation::CreateTable(shared_notes()),
            ],
        },
    ])
}

/// The drop-and-recreate ladder of `owner_drops_and_recreates_its_table`, with a
/// failing 2 -> 3 hop after it.
pub(super) fn owner_recreates_then_fails() -> SchemaDeclaration {
    SchemaDeclaration::new(OWNER_KIT, 3, vec![shared_notes()]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![
                SchemaOperation::DropTable { name: TABLE.to_string() },
                SchemaOperation::CreateTable(shared_notes()),
            ],
        },
        Migration {
            from_version: 2,
            to_version: 3,
            operations: vec![SchemaOperation::Custom {
                sqlite: Some(FAILING_SQLITE.to_string()),
                postgresql: None,
            }],
        },
    ])
}

/// The owner at version 3. Its 1 -> 2 hop drops `shared_notes`, and its 2 -> 3
/// hop fails on a table no ladder creates. Its target declaration names no
/// table, so a replay from 1 runs both hops and then fails.
pub(super) fn owner_drops_then_fails() -> SchemaDeclaration {
    SchemaDeclaration::new(OWNER_KIT, 3, vec![]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![SchemaOperation::DropTable { name: TABLE.to_string() }],
        },
        Migration {
            from_version: 2,
            to_version: 3,
            operations: vec![SchemaOperation::Custom {
                sqlite: Some(REPLAY_FAILING_SQLITE.to_string()),
                postgresql: None,
            }],
        },
    ])
}

/// The dropping kit at version 2. Its 1 -> 2 hop drops `shared_notes` and
/// recreates it with raw DDL. Its target declaration names no table.
pub(super) fn dropping_and_recreating_ladder() -> SchemaDeclaration {
    SchemaDeclaration::new(DROPPING_KIT, 2, vec![]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![
                SchemaOperation::DropTable { name: TABLE.to_string() },
                SchemaOperation::Custom { sqlite: Some(CREATE_SQLITE.to_string()), postgresql: None },
            ],
        },
    ])
}
