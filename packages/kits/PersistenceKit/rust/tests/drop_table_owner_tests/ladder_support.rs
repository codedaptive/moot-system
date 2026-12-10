//! Setup for the DropTable owner tests: `shared_notes` and the owner and dropping kits' ladders.

use super::*;

/// A Custom operation that runs one raw SQLite statement.
pub(super) fn raw(sql: String) -> SchemaOperation {
    SchemaOperation::Custom { sqlite: Some(sql), postgresql: None }
}

/// The 2 -> 3 hop that fails on SQLite.
pub(super) fn failing_hop() -> Migration {
    Migration {
        from_version: 2,
        to_version: 3,
        operations: vec![raw(FAILING_SQLITE.to_string())],
    }
}

/// `shared_notes`: a uuid key and a text note.
pub(super) fn shared_notes() -> TableDeclaration {
    TableDeclaration::new(
        TABLE,
        vec![ColumnDeclaration::uuid("id"), ColumnDeclaration::text("note")],
        vec!["id".to_string()],
    )
}

/// The owner at version 1: `shared_notes` as declared, with no hops.
pub(super) fn owner_layout() -> SchemaDeclaration {
    SchemaDeclaration::new(OWNER_KIT, 1, vec![shared_notes()])
}

/// The dropping kit's ladder to version 3. Its 1 -> 2 hop drops `shared_notes`,
/// recreates it and seeds one row. Its 2 -> 3 hop fails. The kit declares no
/// table of its own.
pub(super) fn dropping_then_failing_ladder() -> SchemaDeclaration {
    SchemaDeclaration::new(DROPPING_KIT, 3, vec![]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![
                SchemaOperation::DropTable { name: TABLE.to_string() },
                raw(CREATE_SQLITE.to_string()),
                raw(seed_sqlite()),
            ],
        },
        failing_hop(),
    ])
}

/// The dropping kit at version 2, with its historical 1 -> 2 DropTable in the
/// declaration. The kit reaches this version before the declaration is opened,
/// so the open has no pending hop.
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

/// The owner at version 2. Its 1 -> 2 hop drops `shared_notes`, creates it
/// again and seeds one row. Its target declaration names the table with the
/// same layout.
pub(super) fn owner_drops_and_recreates_its_table() -> SchemaDeclaration {
    SchemaDeclaration::new(OWNER_KIT, 2, vec![shared_notes()]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![
                SchemaOperation::DropTable { name: TABLE.to_string() },
                SchemaOperation::CreateTable(shared_notes()),
                raw(seed_sqlite()),
            ],
        },
    ])
}

/// The drop-and-recreate ladder of `owner_drops_and_recreates_its_table`, with
/// a failing 2 -> 3 hop after it.
pub(super) fn owner_recreates_then_fails() -> SchemaDeclaration {
    SchemaDeclaration::new(OWNER_KIT, 3, vec![shared_notes()]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![
                SchemaOperation::DropTable { name: TABLE.to_string() },
                SchemaOperation::CreateTable(shared_notes()),
                raw(seed_sqlite()),
            ],
        },
        failing_hop(),
    ])
}

/// The dropping kit at version 2. Its 1 -> 2 hop drops `shared_notes`, recreates
/// it with raw DDL and seeds one row. Its target declaration names no table.
pub(super) fn dropping_and_recreating_ladder() -> SchemaDeclaration {
    SchemaDeclaration::new(DROPPING_KIT, 2, vec![]).with_migrations(vec![
        Migration { from_version: 0, to_version: 1, operations: vec![] },
        Migration {
            from_version: 1,
            to_version: 2,
            operations: vec![
                SchemaOperation::DropTable { name: TABLE.to_string() },
                raw(CREATE_SQLITE.to_string()),
                raw(seed_sqlite()),
            ],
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
            operations: vec![raw(REPLAY_FAILING_SQLITE.to_string())],
        },
    ])
}
