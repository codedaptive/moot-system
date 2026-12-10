//! PostgreSQL `_storagekit_audit`: one layout in both ports (ruling R-35,
//! PERSISTENCEKIT_SPEC B-10).
//!
//! - A database whose audit table has the legacy layout (`hlc_packed`)
//!   is refused at open with a fix-it naming `mootx01 upgrade`, and left as
//!   it was.
//! - `audit_layout_ladder()` is the one declaration let through: its hop
//!   converts the table in place, rows kept, and afterwards the estate opens,
//!   reads and appends normally.
//! - On a table already in the layout the hop does nothing but record
//!   version 1, and it runs again harmlessly.
//! - `writes_the_shared_layout` and `iterate_orders_on_the_split_hlc_columns` check the
//!   layout both ports write. The `audit_layout_ladder_*` tests cover the conversion hop,
//!   and `audit_layout_ladder_hop_text_is_the_shared_fixture` pins the hop's SQL to the
//!   fixture the Swift port reads too, so the two ports convert the same text.
//! - `cross_port_audit_step` is one half of the cross-port test the
//!   `scripts/pg-audit-cross-port.sh` driver runs: the two ports take turns
//!   on one database, each checking every event the other wrote and then
//!   appending its own.
//!
//! Live cases run only when PERSISTENCEKIT_PG_URL names a scratch server;
//! each makes its own database.

mod support;
mod support_cross_port;
mod support_packed;

mod ladder;
mod shared_layout;
