//! Table-name registration refusal on SQLite and InMemory (R-85, contract
//! section 4, R-REG R1-R6), through the public `Storage` API and
//! `SqliteStorage::replay_ladder`, the entry points the server uses.
//!
//! Every refusal is decided before any SQL runs and before any state is
//! merged: `open`, `migrate` and `replay_ladder` run
//! `SchemaDeclaration::validate_table_names` first. The error payload is the
//! first failing name in the order the declaration lists them. Each refusal
//! test asserts the exact `StorageError::InvalidIdentifier { name }` value,
//! that no table was created (the "nothing left behind" check), and that the
//! kit's stored schema version did not move.
//!
//! Table probes: SQLite reads `sqlite_master` through a separate read-only
//! connection on the same file. InMemory has no table listing, so a table is
//! probed with `RowStore::count`, which fails with `InvalidQuery` for a table
//! it does not hold and succeeds for one it does. Each probe has a positive
//! control in this suite, so a probe that always reports "absent" cannot make
//! a refusal test pass by accident.
//!
//! The C2 vectors (table-name-i21 step 2) extend the refusal to column, index
//! and migration-operation names: R1-R9 and the pass vector, in the
//! `sqlite_refusals` and `inmemory_refusals` modules, in
//! `table_name_registration_tests/c2_sqlite.rs` and `c2_inmemory.rs`.
//! Each module's test names are the vector names, one for one with the Swift
//! suite. InMemory has no column listing, so its R7-R9 cases check the exact
//! refusal and the stored version; the SQLite cases also probe the columns.
//!
//! The `..._on_existing` SQLite twins of R1-R6 open a populated file at
//! version 1 with a declaration that adds a bad name, and assert the file is
//! untouched. These exercise `open` on a seeded file; read-only registration is
//! covered by `open_existing_tests`. `replay_ladder_refuses_bad_hop_column`
//! checks that a bad name in a later hop refuses the whole replay before the
//! earlier hop's SQL runs.

mod support;
mod support_c2;
mod support_existing;

mod c2_inmemory;
mod c2_sqlite;
mod inmemory_open;
mod probes;
mod sqlite_open;
