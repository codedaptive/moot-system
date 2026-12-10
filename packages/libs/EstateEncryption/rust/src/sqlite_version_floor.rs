//! The lowest linked SQLite version this build supports.

/// The lowest SQLite version this build supports, in `SQLITE_VERSION_NUMBER` form:
/// `3_053_001` is 3.53.1. It is the version the vendored SQLCipher 4.16.0 amalgamation
/// reports, so the gate has been run against exactly this engine. The floor is the linked
/// version, not a version chosen ahead of the link. A change to the linked engine
/// must change this constant and the SPEC floor section together: the live-engine tests in
/// `sqlite_floor_tests.rs` fail until both agree. The Swift port states its own floor in
/// `sqliteVersionFloor` and shares no constant; both hold 3.53.1 because both link it.
pub const SQLITE_VERSION_FLOOR: i32 = 3_053_001;
