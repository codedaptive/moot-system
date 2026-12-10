// sqlcipher_engine_version_tests.rs
//
// Engine-identity guard for the Rust port of PersistenceKit.
//
// What this proves: the SQLite engine the shared test program links (the one persistence-kit
// reaches through its rusqlite dependency) reports the version triple of the one
// vendored amalgamation that the Swift port also links:
//
//   packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c
//     SQLITE_VERSION          "3.53.1"
//     CIPHER_VERSION_NUMBER   4.16.0,  CIPHER_VERSION_BUILD community
//
// The version strings are the observable identity of that copy: two builds that
// report the same triple are the same engine release. A failure here means the Rust
// port is linking a different engine from the vendored copy, and the two ports no
// longer run the same engine.
//
// Coverage: an in-memory connection answers the codec and core version pins, and the rusqlite library
// accessor reports the SQLite core version. The same pins on a file opened through
// SqliteStorage (the production open path) are in the integration group, in
// tests/integration/sqlcipher_engine_version_file_tests.rs.

use rusqlite::Connection;

/// The codec version the Rust port must report, the same as the Swift port.
const EXPECTED_CIPHER_VERSION: &str = "4.16.0 community";

/// The SQLite core version the Rust port must report, the same as the Swift port.
const EXPECTED_SQLITE_VERSION: &str = "3.53.1";

/// Runs `sql` on `conn` and returns the first column of the first row as text.
/// A statement that does not answer panics: on the linked engine every query
/// used here must return a row.
fn first_text(conn: &Connection, sql: &str) -> String {
    conn.query_row(sql, [], |row| row.get::<_, String>(0))
        .unwrap_or_else(|e| panic!("`{sql}` must answer on the linked engine: {e}"))
}

/// `PRAGMA cipher_version` on an in-memory connection must return the vendored
/// SQLCipher codec version. A plain SQLite build answers no row for this PRAGMA,
/// so a missing answer also fails here.
#[test]
fn memory_connection_reports_sqlcipher_4_16_0_community() {
    let conn = persistence_kit::sqlite_open_v2(":memory:", rusqlite::OpenFlags::default())
        .expect("SQLite initialization must succeed").expect("open :memory: connection");
    let got = first_text(&conn, "PRAGMA cipher_version");
    assert_eq!(
        got, EXPECTED_CIPHER_VERSION,
        "PRAGMA cipher_version must be \"4.16.0 community\" (the Rust port links the \
         vendored copy at packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c)"
    );
}

/// `SELECT sqlite_version()` on an in-memory connection must return the SQLite core
/// version of the vendored amalgamation.
#[test]
fn memory_connection_reports_sqlite_3_53_1() {
    let conn = persistence_kit::sqlite_open_v2(":memory:", rusqlite::OpenFlags::default())
        .expect("SQLite initialization must succeed").expect("open :memory: connection");
    let got = first_text(&conn, "SELECT sqlite_version()");
    assert_eq!(
        got, EXPECTED_SQLITE_VERSION,
        "sqlite_version() must be \"3.53.1\" (SQLITE_VERSION of the vendored copy at \
         packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c)"
    );
}

/// `rusqlite::version()` reports `sqlite3_libversion()` of the library rusqlite
/// linked into this binary. It must agree with the SQL-level answer above.
#[test]
fn rusqlite_library_version_is_sqlite_3_53_1() {
    let got = rusqlite::version();
    assert_eq!(
        got, EXPECTED_SQLITE_VERSION,
        "rusqlite::version() (sqlite3_libversion) must be \"3.53.1\" (the Rust port \
         links the vendored copy at packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c)"
    );
}

