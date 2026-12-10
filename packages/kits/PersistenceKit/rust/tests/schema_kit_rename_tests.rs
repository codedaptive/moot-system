//! `Storage::rename_schema_kit` (SPEC I-7a) on the SQLite and in-memory
//! backends.
//!
//! The SQLite replay probe is a migration step that inserts one row into a
//! probe table: one row means the ladder ran once, at the original open; a
//! second row means it replayed. That replay is the failure the rename
//! exists to prevent.
//!
//! S-23 (K-498) contract: a successful SQLite rename moves the table ownership
//! of the old kit id to the new id, in the same level as the ledger UPDATE, and
//! a level that rolls back undoes the move. The S-23 tests (`s23_ownership.rs`)
//! observe ownership through the registered declaration: a migrate under
//! the owning id replaces the declaration, and a migrate under any other id
//! does not.
//!
//! S-50 (K-549) contract: a rolled-back level restores the table declarations a
//! migrate inside it replaced or added, and ownership, as the S-23 undo log does
//! for a rename. The S-50 tests (`s50_declarations.rs`) observe the declarations
//! through the typed decode of `query` and through the inventory snapshot's
//! column list. A rolled-back nested level restores only its own entries, and a
//! committed migrate keeps its declarations.
//!
//! S-59 (K-568) contract: a migrate that is refused (a ladder hole) or fails in
//! its first hop leaves the table declarations and the ledger where they were.
//! The S-59 tests run V1 and V2 outside a transaction on SQLite, InMemory and
//! PostgreSQL, and V3 and V4 (the owner catches the failure and commits) on SQLite
//! and InMemory. They observe the registry the same way the S-50 tests do: through
//! the typed decode of `query` and the inventory snapshot, and through whether a
//! table can be read.
//!
//! S-88 contract: when a migrate has at least one pending hop, its declared tables
//! and their triggers are created inside the first pending hop's transaction, so a
//! failed first hop leaves no new table. The S-88 tests (T1) run on all three
//! backends, outside a transaction and caught-then-committed.
//!
//! S-89 contract: after each hop commits, the backend registers the declarations
//! that hop produced, so a later hop's failure leaves the registry matching the
//! committed schema. The S-89 tests (T2) run on all three backends outside a
//! transaction, and on SQLite and InMemory caught-then-committed. The registry is
//! crate-private, so these tests observe it through typed reads and writes.
//!
//! K-631: the V2 twins for InMemory and PostgreSQL share one first-hop failure:
//! the pinned operations on `records` (`score`, then a NOT NULL `ref_id` with no
//! default). It fails with `MigrationFailed` at version 2. The SQLite V2 twins keep
//! their Custom statement.

mod support;
mod support_layouts;
mod support_renames;
mod support_hops;
mod support_records;
mod support_hop_targets;
mod support_hop_asserts;
mod ledger;
mod s23_ownership;
mod s50_declarations;
mod s59_refused_migrate;
mod s88_first_hop;
mod s89_later_hop;
