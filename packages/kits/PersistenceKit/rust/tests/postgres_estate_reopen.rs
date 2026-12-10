//! PostgreSQL: one database is one estate (PERSISTENCEKIT_SPEC, ruling R-10).
//!
//! The connection string names the estate. Its tables live in one fixed
//! schema whose name carries no estate ID, so an open of the same database
//! under a newly minted estate ID (what callers do on every start) reaches the
//! data an earlier open wrote. Two storages opening one fresh database at the
//! same moment both succeed and share that one schema.
//!
//! Live cases run only when
//! PERSISTENCEKIT_PG_URL names a scratch server; each makes its own database.

mod support;
mod support_ial;

mod index_after_ladder;
mod reopen;
