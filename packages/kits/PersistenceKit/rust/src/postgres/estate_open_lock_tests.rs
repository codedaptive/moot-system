//! The fixed estate and archive schema names, concurrent schema-creation tolerance and the estate-open lock key.

use super::{
    is_concurrent_schema_creation, SqlState, ARCHIVE_SCHEMA_NAME, ESTATE_OPEN_LOCK_KEY,
    ESTATE_SCHEMA_NAME,
};

/// The schema names are the fixed names of SPEC I-9a. No server needed.
#[test]
fn estate_and_archive_schema_names_are_fixed() {
    assert_eq!(ESTATE_SCHEMA_NAME, "moot");
    assert_eq!(ARCHIVE_SCHEMA_NAME, "moot_archive");
}

/// A concurrent creator of the estate schema makes the loser raise 23505
/// or 42P06; both mean the schema exists and are tolerated. Any other
/// SQLSTATE (42501 insufficient privilege here) or none is a failure.
#[test]
fn concurrent_schema_creation_tolerates_only_23505_and_42p06() {
    assert!(is_concurrent_schema_creation(Some(&SqlState::from_code("23505"))));
    assert!(is_concurrent_schema_creation(Some(&SqlState::from_code("42P06"))));
    assert!(!is_concurrent_schema_creation(Some(&SqlState::from_code("42501"))));
    assert!(!is_concurrent_schema_creation(None));
}

/// The estate-open lock key is the one both ports hold: ASCII "mootopen".
/// Pins the value of the Swift port's `PostgreSQLBackend.estateOpenLockKey`;
/// drift in either port fails its suite.
#[test]
fn estate_open_lock_key_is_the_shared_mootopen_key() {
    assert_eq!(ESTATE_OPEN_LOCK_KEY, 0x6D6F6F746F70656E);
    assert_eq!(&ESTATE_OPEN_LOCK_KEY.to_be_bytes(), b"mootopen");
}
