//! The linked SQLite engine is the one the Swift port links: SQLCipher 4.16.0 on SQLite 3.53.1.
//!
//! This crate's migration tests open raw rusqlite connections next to persistence-kit's. Cargo
//! feature unification is graph wide, so a `bundled*` rusqlite feature named here would make
//! libsqlite3-sys compile its own older engine (SQLite 3.39.4, SQLCipher 4.5.3) for the whole test
//! binary, and nothing would fail to compile. These assertions read the engine actually linked into
//! this binary, on an in-memory connection, so they fail while a bundled feature is on.
//!
//! A deliberate engine bump changes the two constants below together with the SQLite floor in
//! EstateEncryption and the engine pin in PersistenceKit. The shape follows the GeniusLocusKit
//! and EstateEncryption engine gates.

// Links the vendored engine into this test binary. Without a direct reference the binary names
// only rusqlite and the linker finds no sqlite3_* / ERR_* symbols from libsqlcipher.a.
extern crate sqlcipher;

/// The linked SQLite version as `rusqlite::version_number()` encodes it: 3.53.1 is 3_053_001.
const LINKED_SQLITE_VERSION: i32 = 3_053_001;

/// The text `PRAGMA cipher_version` must start with. A prefix match leaves room for the
/// "community" suffix SQLCipher appends.
const LINKED_SQLCIPHER_VERSION_PREFIX: &str = "4.16.0";

/// The linked SQLite is exactly 3.53.1; the bundled engine reports 3_039_004 and fails here.
#[test]
fn linked_sqlite_version_number_is_3_53_1() {
    let _engine = crate::conformance::open_gated(":memory:");
    assert_eq!(
        rusqlite::version_number(),
        LINKED_SQLITE_VERSION,
        "the linked SQLite is not 3.53.1: a bundled* rusqlite feature in the crate graph links \
         libsqlite3-sys's own engine instead of the vendored SQLCipher 4.16.0"
    );
}

/// The linked SQLCipher is 4.16.0. A build without SQLCipher returns no row, which also fails.
#[test]
fn linked_sqlcipher_cipher_version_starts_with_4_16_0() {
    let conn = crate::conformance::open_gated(":memory:");
    let cipher_version: Option<String> = conn
        .query_row("PRAGMA cipher_version", [], |row| row.get(0))
        .expect("PRAGMA cipher_version must return a row: the linked engine is not SQLCipher");
    let cipher_version = cipher_version.expect("PRAGMA cipher_version returned NULL");
    assert!(
        cipher_version.starts_with(LINKED_SQLCIPHER_VERSION_PREFIX),
        "the linked SQLCipher reports {cipher_version:?}, not a 4.16.0 build: a bundled* rusqlite \
         feature in the crate graph links libsqlite3-sys's own SQLCipher"
    );
}
