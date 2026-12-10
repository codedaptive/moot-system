//! Whitebox checks of the registered declaration and the owner map for a
//! cross-kit DropTable (K-641), a drop and recreate (K-642) and a replayed
//! ladder (K-674).
//!
//! `Inner::table_kit_ids` (the owner of each table) and `Inner::schema.tables`
//! (the registered declarations) are crate-private, so these checks sit beside
//! the backend. They cover the same declarations/DDL cases as the typed-read
//! tests in `rust/tests/drop_table_owner_tests.rs` and `rust/tests/drop_table_owner_tests/`, whose integration variants
//! also seed rows. Each check names the state that a dropped or recreated table
//! must keep or lose.
//!
//! This module covers successful pruning/publication, the committed-hop state
//! after a later hop fails, and the `replay_ladder` entry. That failure stops
//! the final registration from masking the per-hop site. A replay publishes its
//! declaration view only after its replay level succeeds, so a failed replay
//! leaves the view as it was. A successful replay by the owning kit prunes the
//! owner's dropped table, also inside an enclosing transaction, and the
//! enclosing rollback restores the view. The rollback restoration of a migrate
//! is covered separately by `s50_rollback_declarations`.
//!
//! The fixtures are in `support.rs` and `ladders.rs`; the checks are in
//! `migrate_drop.rs` (K-641, K-642) and `replay_drop.rs` (K-674).

use super::*;
use crate::schema::{ColumnDeclaration, Migration, SchemaDeclaration, SchemaOperation, TableDeclaration};
use crate::test_scratch::{ScratchDir, Scratched};

mod ladders;
mod migrate_drop;
mod replay_drop;
mod support;
