//! SQLite refuses a bad table name at open, migrate and ladder replay.

use crate::common;
use common::ScratchDir;
use persistence_kit::schema::{ColumnDeclaration, IndexDeclaration, Migration, SchemaOperation};
use persistence_kit::Storage;
use super::support::*;

// ─────────────────────────────────────────────────────────────────
// R1-R5 on SQLite
// ─────────────────────────────────────────────────────────────────

/// R1 (SQLite): `open` with a table named `a"b` is refused with that exact
/// name before any SQL runs. The name carries a double quote, the character
/// that breaks out of a quoted identifier. Afterwards no table named `a"b`
/// exists and the kit's stored version is still 0.
#[test]
fn sqlite_open_refuses_a_table_name_with_a_double_quote() {
    let dir = ScratchDir::new("tnr_sqlite_r1");
    let path = dir.file("estate.db");
    let storage = sqlite_at(&path);
    assert_eq!(storage.open(&schema(1, vec![table(r#"a"b"#)])), Err(refused(r#"a"b"#)));
    assert!(!sqlite_has_table(&path, r#"a"b"#), "no table named a\"b may be left behind");
    assert_eq!(storage.current_schema_version_for(KIT).unwrap(), 0, "a refused open stamps nothing");
}

/// R2 (SQLite): `open` with a table named `9abc` is refused with that exact
/// name. A leading digit is outside `[A-Za-z_]`, so the name is not a
/// valid SQL identifier for this kit. The table is not created.
#[test]
fn sqlite_open_refuses_a_table_name_that_starts_with_a_digit() {
    let dir = ScratchDir::new("tnr_sqlite_r2");
    let path = dir.file("estate.db");
    let storage = sqlite_at(&path);
    assert_eq!(storage.open(&schema(1, vec![table("9abc")])), Err(refused("9abc")));
    assert!(!sqlite_has_table(&path, "9abc"), "no table named 9abc may be left behind");
    assert_eq!(storage.current_schema_version_for(KIT).unwrap(), 0, "a refused open stamps nothing");
}

/// R3 (SQLite): an index whose table is `bad-name` refuses the whole `open`,
/// even though the schema also declares a valid table `t_ok`. The index's
/// table name is checked before any table is created, so `t_ok` must not
/// exist afterwards.
#[test]
fn sqlite_open_refuses_an_index_on_a_bad_table_and_creates_no_valid_table() {
    let dir = ScratchDir::new("tnr_sqlite_r3");
    let path = dir.file("estate.db");
    let storage = sqlite_at(&path);
    let bad_index = IndexDeclaration::new("idx_bad", "bad-name", vec!["id".to_string()]);
    let declared = schema(1, vec![table("t_ok")]).with_indices(vec![bad_index]);
    assert_eq!(storage.open(&declared), Err(refused("bad-name")));
    assert!(!sqlite_has_table(&path, "t_ok"), "the valid table must not be created when the open is refused");
    assert_eq!(storage.current_schema_version_for(KIT).unwrap(), 0, "a refused open stamps nothing");
}

/// R4 (SQLite): an estate opened at version 1 and then migrated to version 2
/// by a hop that creates the table `x"y` is refused by name. The stored
/// version stays 1, and `x"y` is not created.
#[test]
fn sqlite_migrate_refuses_a_create_table_hop_with_a_bad_name_and_keeps_the_version() {
    let dir = ScratchDir::new("tnr_sqlite_r4");
    let path = dir.file("estate.db");
    let storage = sqlite_at(&path);
    storage.open(&schema(1, vec![table("t_ok")])).expect("v1 opens");
    assert_eq!(storage.current_schema_version_for(KIT).unwrap(), 1);

    let v2 = schema(2, vec![table("t_ok")]).with_migrations(vec![Migration {
        from_version: 1,
        to_version: 2,
        operations: vec![SchemaOperation::CreateTable(table(r#"x"y"#))],
    }]);
    assert_eq!(storage.migrate(&v2), Err(refused(r#"x"y"#)));
    assert_eq!(storage.current_schema_version_for(KIT).unwrap(), 1, "the stored version must not move");
    assert!(!sqlite_has_table(&path, r#"x"y"#), "no table named x\"y may be left behind");
}

/// R5 (SQLite): with the tables declared as `t_ok`, `a"b`, `9abc`, the error
/// names `a"b`. It is the first failing name in declaration order, so the
/// later `9abc` is not reported. Nothing is created, not even the valid
/// `t_ok` declared before it.
#[test]
fn sqlite_open_names_the_first_failing_table_in_declaration_order() {
    let dir = ScratchDir::new("tnr_sqlite_r5");
    let path = dir.file("estate.db");
    let storage = sqlite_at(&path);
    let declared = schema(1, vec![table("t_ok"), table(r#"a"b"#), table("9abc")]);
    assert_eq!(storage.open(&declared), Err(refused(r#"a"b"#)));
    assert!(!sqlite_has_table(&path, "t_ok"), "no table may be created by a refused open");
    assert!(!sqlite_has_table(&path, "9abc"), "no table may be created by a refused open");
}

// ─────────────────────────────────────────────────────────────────
// R6 on SQLite: the ladder entry point
// ─────────────────────────────────────────────────────────────────

/// Positive control for R6: the same ladder with valid names replays and adds
/// column `a` to `things`. Passes on base. It shows that the column is absent
/// in the refusal test below because of the refusal, not because the replay
/// never adds columns.
#[test]
fn sqlite_replay_ladder_with_valid_names_adds_the_hop_column() {
    let dir = ScratchDir::new("tnr_sqlite_r6_control");
    let path = dir.file("estate.db");
    let storage = sqlite_at(&path);
    storage.open(&schema(20, vec![table("things")])).expect("stamp 20");
    assert!(!sqlite_has_column(&path, "things", "a"), "the column must not exist before the replay");

    let valid = schema(20, vec![table("things")]).with_migrations(vec![Migration {
        from_version: 10,
        to_version: 20,
        operations: vec![SchemaOperation::AddColumn {
            table: "things".to_string(),
            column: ColumnDeclaration::text("a").nullable(),
        }],
    }]);
    storage.replay_ladder(&valid, 10).expect("a valid ladder replays");
    assert!(sqlite_has_column(&path, "things", "a"), "the replay must add column a");
}

/// R6 (SQLite): `replay_ladder` with a hop whose table name is `a"b` is
/// refused by name before any SQL runs. Hop one is valid and would add
/// column `a` to `things` if the replay ran it, so the test asserts that
/// column `a` is absent afterwards. That absence shows the refusal came
/// before every hop's SQL, not part of the way through the ladder.
#[test]
fn sqlite_replay_ladder_refuses_a_bad_hop_before_any_sql_runs() {
    let dir = ScratchDir::new("tnr_sqlite_r6");
    let path = dir.file("estate.db");
    let storage = sqlite_at(&path);
    // Stamp 20 with a declaration that has no hops, so `things` exists at its
    // declared shape and the ladder's column `a` is genuinely missing.
    storage.open(&schema(20, vec![table("things")])).expect("stamp 20");

    assert_eq!(storage.replay_ladder(&ladder_with_bad_hop_two(), 10), Err(refused(r#"a"b"#)));
    assert!(
        !sqlite_has_column(&path, "things", "a"),
        "the valid hop must not run: the refusal comes before any SQL"
    );
    assert!(!sqlite_has_table(&path, r#"a"b"#), "no table named a\"b may be left behind");
}
