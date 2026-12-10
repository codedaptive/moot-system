//! The SQLite C2 vectors.

use crate::common;
use common::ScratchDir;
use persistence_kit::schema::{ColumnDeclaration, Migration, SchemaOperation};
use persistence_kit::Storage;
use super::support::*;
use super::support_c2::*;
use super::support_existing::*;

/// The SQLite C2 vectors. Each test runs in a scratch database of its own.
mod sqlite_refusals {
    use super::*;

    /// R1 (SQLite): a column named `a"b` is refused by name at `open`, before
    /// any DDL runs. No `t_ok` is created and the stored version stays 0.
    #[test]
    fn refuses_column_with_quote() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r1");
        let path = dir.file("estate.db");
        let storage = sqlite_at(&path);
        assert_open_refused(&storage, &declaration_with_column(r#"a"b"#), r#"a"b"#, || {
            sqlite_has_table(&path, "t_ok")
        });
    }

    /// R2 (SQLite): a column named `bad-name` is refused by name at `open`.
    /// SQLite would accept the hyphen inside its quotes, so the refusal is the
    /// registration rule alone.
    #[test]
    fn refuses_column_with_hyphen() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r2");
        let path = dir.file("estate.db");
        let storage = sqlite_at(&path);
        assert_open_refused(&storage, &declaration_with_column("bad-name"), "bad-name", || {
            sqlite_has_table(&path, "t_ok")
        });
    }

    /// R3 (SQLite): a column named `1col` is refused by name at `open`. The
    /// leading digit is outside `[A-Za-z_]`.
    #[test]
    fn refuses_column_with_leading_digit() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r3");
        let path = dir.file("estate.db");
        let storage = sqlite_at(&path);
        assert_open_refused(&storage, &declaration_with_column("1col"), "1col", || {
            sqlite_has_table(&path, "t_ok")
        });
    }

    /// R4 (SQLite): a column named `é` (U+00E9) is refused by name at `open`.
    /// The rule is ASCII only.
    #[test]
    fn refuses_column_with_non_ascii_letter() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r4");
        let path = dir.file("estate.db");
        let storage = sqlite_at(&path);
        assert_open_refused(&storage, &declaration_with_column("\u{e9}"), "\u{e9}", || {
            sqlite_has_table(&path, "t_ok")
        });
    }

    /// R5 (SQLite): an index named `idx"x` on `t_ok(c_1)` is refused by its
    /// name. The table and its column are valid; `t_ok` is not created.
    #[test]
    fn refuses_index_name_with_quote() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r5");
        let path = dir.file("estate.db");
        let storage = sqlite_at(&path);
        assert_open_refused(&storage, &declaration_with_index(r#"idx"x"#, &["c_1"]), r#"idx"x"#, || {
            sqlite_has_table(&path, "t_ok")
        });
    }

    /// R6 (SQLite): an index `idx_ok` on `t_ok` that lists the column `c"d`
    /// (next to the valid `c_1`) is refused by that column name. The index
    /// name and table are valid; `t_ok` is not created.
    #[test]
    fn refuses_index_column_with_quote() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r6");
        let path = dir.file("estate.db");
        let storage = sqlite_at(&path);
        assert_open_refused(&storage, &declaration_with_index("idx_ok", &["c_1", r#"c"d"#]), r#"c"d"#, || {
            sqlite_has_table(&path, "t_ok")
        });
    }

    /// R7 (SQLite): a version-1 to version-2 hop that adds column `x"y` to
    /// `t_ok` is refused by that name. The stored version stays 1 and the
    /// column is not added.
    #[test]
    fn refuses_add_column_with_quote() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r7");
        let path = dir.file("estate.db");
        let storage = sqlite_at(&path);
        let operation = SchemaOperation::AddColumn {
            table: "t_ok".to_string(),
            column: ColumnDeclaration::text(r#"x"y"#).nullable(),
        };
        assert_migrate_refused(&storage, operation, r#"x"y"#);
        assert!(!sqlite_has_column(&path, "t_ok", r#"x"y"#), "the refused column must not be added");
    }

    /// R8 (SQLite): a hop that renames `t_ok.c_1` to `new-name` is refused by
    /// the target name. The stored version stays 1, `c_1` is still there and
    /// `new-name` is not.
    #[test]
    fn refuses_rename_column_target_with_hyphen() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r8");
        let path = dir.file("estate.db");
        let storage = sqlite_at(&path);
        let operation = SchemaOperation::RenameColumn {
            table: "t_ok".to_string(),
            from: "c_1".to_string(),
            to: "new-name".to_string(),
        };
        assert_migrate_refused(&storage, operation, "new-name");
        assert!(sqlite_has_column(&path, "t_ok", "c_1"), "the rename must not run: c_1 is still there");
        assert!(!sqlite_has_column(&path, "t_ok", "new-name"), "the rename must not run: new-name is absent");
    }

    /// R9 (SQLite): a hop that drops index `idx;drop` is refused by that
    /// name. A `DropIndex` carries an index name, and the name is checked
    /// before any `DROP INDEX` runs.
    #[test]
    fn refuses_drop_index_name_with_semicolon() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r9");
        let storage = sqlite_at(&dir.file("estate.db"));
        assert_migrate_refused(&storage, SchemaOperation::DropIndex { name: "idx;drop".to_string() }, "idx;drop");
    }

    /// R1 on an existing file (SQLite): a column named `a"b` is refused by name
    /// on a populated estate, and the file is left as it was.
    #[test]
    fn refuses_column_with_quote_on_existing() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r1_existing");
        let path = dir.file("estate.db");
        assert_refused_on_existing(&path, &declaration_with_column(r#"a"b"#), r#"a"b"#);
    }

    /// R2 on an existing file (SQLite): a column named `bad-name` is refused by
    /// name on a populated estate, and the file is left as it was.
    #[test]
    fn refuses_column_with_hyphen_on_existing() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r2_existing");
        let path = dir.file("estate.db");
        assert_refused_on_existing(&path, &declaration_with_column("bad-name"), "bad-name");
    }

    /// R3 on an existing file (SQLite): a column named `1col` is refused by name
    /// on a populated estate, and the file is left as it was.
    #[test]
    fn refuses_column_with_leading_digit_on_existing() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r3_existing");
        let path = dir.file("estate.db");
        assert_refused_on_existing(&path, &declaration_with_column("1col"), "1col");
    }

    /// R4 on an existing file (SQLite): a column named `é` (U+00E9) is refused
    /// by name on a populated estate, and the file is left as it was.
    #[test]
    fn refuses_column_with_non_ascii_letter_on_existing() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r4_existing");
        let path = dir.file("estate.db");
        assert_refused_on_existing(&path, &declaration_with_column("\u{e9}"), "\u{e9}");
    }

    /// R5 on an existing file (SQLite): an index named `idx"x` on `t_ok(c_1)` is
    /// refused by name on a populated estate, and the file is left as it was.
    #[test]
    fn refuses_index_name_with_quote_on_existing() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r5_existing");
        let path = dir.file("estate.db");
        assert_refused_on_existing(&path, &declaration_with_index(r#"idx"x"#, &["c_1"]), r#"idx"x"#);
    }

    /// R6 on an existing file (SQLite): an index `idx_ok` listing the column
    /// `c"d` is refused by that column name on a populated estate, and the file
    /// is left as it was.
    #[test]
    fn refuses_index_column_with_quote_on_existing() {
        let dir = ScratchDir::new("tnr_sqlite_c2_r6_existing");
        let path = dir.file("estate.db");
        assert_refused_on_existing(&path, &declaration_with_index("idx_ok", &["c_1", r#"c"d"#]), r#"c"d"#);
    }

    /// Replay ladder (SQLite): a two-hop ladder whose second hop adds the column
    /// `x"y` to the existing `things` table is refused by that column name before
    /// any hop's SQL runs. Hop one is valid and would add column `a` to `things`
    /// if the replay ran it, so the absence of `a` afterwards shows the whole
    /// ladder was checked first, and not hop by hop as the replay went.
    #[test]
    fn replay_ladder_refuses_bad_hop_column() {
        let dir = ScratchDir::new("tnr_sqlite_c2_ladder");
        let path = dir.file("estate.db");
        let storage = sqlite_at(&path);
        storage.open(&schema(20, vec![table("things")])).expect("stamp 20");
        let before = sqlite_table_names(&path);
        let ladder = schema(20, vec![table("things")]).with_migrations(vec![
            Migration {
                from_version: 10,
                to_version: 19,
                operations: vec![SchemaOperation::AddColumn {
                    table: "things".to_string(),
                    column: ColumnDeclaration::text("a").nullable(),
                }],
            },
            Migration {
                from_version: 19,
                to_version: 20,
                operations: vec![SchemaOperation::AddColumn {
                    table: "things".to_string(),
                    column: ColumnDeclaration::text(r#"x"y"#).nullable(),
                }],
            },
        ]);
        assert_eq!(storage.replay_ladder(&ladder, 10), Err(refused(r#"x"y"#)));
        assert!(
            !sqlite_has_column(&path, "things", "a"),
            "the valid first hop must not run: the refusal comes before any SQL"
        );
        assert_eq!(sqlite_table_names(&path), before, "a refused replay must leave the table list as it was");
    }

    /// Pass vector (SQLite): `t_ok` with columns `c_1`, `_c` and the reserved
    /// word `order`, indexed on `c_1` and on `order`, registers; a row written
    /// through the row store reads back with its `order` value. The DDL must
    /// quote every declared name for this to hold.
    #[test]
    fn accepts_reserved_word_column_and_round_trips_a_row() {
        let dir = ScratchDir::new("tnr_sqlite_c2_pass");
        let storage = sqlite_at(&dir.file("estate.db"));
        storage.open(&pass_declaration()).expect("the valid declaration registers");
        assert_pass_round_trip(&storage);
    }
}
