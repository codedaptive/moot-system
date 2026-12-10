// sqlcipher_engine_version_file_tests.rs
//
// Engine-identity guard on the production open path of the Rust port of PersistenceKit.
//
// What this proves: a database file opened through `SqliteStorage::new` is served by the
// vendored amalgamation that the Swift port also links:
//
//   packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c
//     SQLITE_VERSION          "3.53.1"
//     CIPHER_VERSION_NUMBER   4.16.0,  CIPHER_VERSION_BUILD community
//
// It opens a real SQLite file in a scratch directory, so it is an integration test. The
// in-memory and library-accessor pins are unit tests in tests/sqlcipher_engine_version_tests.rs.

use persistence_kit::{BackendConfiguration, EstateConfiguration, SqliteStorage};
use rusqlite::Connection;
use uuid::Uuid;

use crate::common;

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

/// A database file opened through the production `SqliteStorage::new` path must be
/// served by the same pinned engine. The storage holds the file open while a raw
/// rusqlite connection reads both PRAGMAs from it, so the answer comes from the
/// file the storage is using rather than from a separate in-memory handle.
///
/// The file is plaintext (no encryption config), so `PRAGMA cipher_version` answers
/// the codec build without a key. Every resource is removed on return: the raw
/// connection and the storage drop before the scratch directory is removed.
#[test]
fn sqlite_storage_file_reports_sqlcipher_4_16_0_and_sqlite_3_53_1() {
    let dir = common::ScratchDir::new("pk-sqlcipher-engine");
    let path = dir.file("estate.sqlite3");
    let _storage = SqliteStorage::new(EstateConfiguration::new(
        Uuid::new_v4(),
        BackendConfiguration::Sqlite {
            path: path.clone(),
            busy_timeout_secs: 5.0,
        },
    ))
    .expect("SqliteStorage::new must succeed");

    let conn = persistence_kit::sqlite_open_v2(&path, rusqlite::OpenFlags::default())
        .expect("SQLite initialization must succeed").expect("raw connection to the storage's file");

    let cipher = first_text(&conn, "PRAGMA cipher_version");
    assert_eq!(
        cipher, EXPECTED_CIPHER_VERSION,
        "PRAGMA cipher_version on a SqliteStorage file must be \"4.16.0 community\" \
         (the Rust port links the vendored copy at packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c)"
    );

    let sqlite = first_text(&conn, "SELECT sqlite_version()");
    assert_eq!(
        sqlite, EXPECTED_SQLITE_VERSION,
        "sqlite_version() on a SqliteStorage file must be \"3.53.1\" (SQLITE_VERSION of \
         the vendored copy at packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c)"
    );
}
