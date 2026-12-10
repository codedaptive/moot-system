//! GC pin via snapshot-registry minimum HLC.
//!
//! The maintenance vacuum must not delete tombstoned/superseded rows
//! that are newer than the oldest live snapshot's HLC. This module
//! provides the "minimum retainable HLC" query: the MIN(hlc) across
//! all snapshots. When no snapshots exist, returns None — meaning all
//! rows are vacuumable.

mod is_pinned;
mod minimum_retainable_hlc;

pub use is_pinned::is_pinned;
pub use minimum_retainable_hlc::minimum_retainable_hlc;
