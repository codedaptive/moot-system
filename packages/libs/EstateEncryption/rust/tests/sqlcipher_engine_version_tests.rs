// sqlcipher_engine_version_tests.rs
//
// Engine-identity guard for the Rust port of EstateEncryption.
//
// What this proves: the SQLite engine this test binary links (the one estate-encryption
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
// longer run the same engine (R-100, R-101).
//
// Coverage: an in-memory connection answers all three pins; the rusqlite library
// accessors report the SQLite core version and its numeric form, which is also the
// value `estate_encryption::SQLITE_VERSION_FLOOR` must hold (the floor is the linked
// version, and f04 in src/sqlite_floor_tests/engine_checks.rs fails until the two agree); and a
// keyed file database is written, closed, reopened with the key and read back, with
// its first bytes checked against the plaintext magic, so the codec is shown to be
// linked and encrypting rather than only reporting a version string.
//
// Run with `make test-one DIR=packages/libs/EstateEncryption/rust`. A bare `cargo test`
// is a bypass: it builds into a stray target directory.

use estate_encryption::SQLITE_VERSION_FLOOR;
use rusqlite::Connection;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};

/// The codec version the Rust port must report, the same as the Swift port.
const EXPECTED_CIPHER_VERSION: &str = "4.16.0 community";

/// The SQLite core version the Rust port must report, the same as the Swift port.
const EXPECTED_SQLITE_VERSION: &str = "3.53.1";

/// `SQLITE_VERSION_NUMBER` of 3.53.1: `major * 1_000_000 + minor * 1_000 + patch`,
/// SQLite's own encoding (3 * 1_000_000 + 53 * 1_000 + 1).
const EXPECTED_SQLITE_VERSION_NUMBER: i32 = 3_053_001;

/// A 32-byte raw key as 64 hex digits, the shape `PRAGMA key = "x'...'"` takes for a
/// raw key (ESTATEENCRYPTION_SPEC E-2). The bytes count up from 0x10 so a transposed
/// or truncated key is a different key. It guards a scratch file removed on return and
/// is not an estate key.
const RAW_KEY_HEX: &str = "101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f";

/// A second raw key, differing from `RAW_KEY_HEX` in every byte, used to show that the
/// codec rejects a key that did not write the file.
const WRONG_KEY_HEX: &str = "f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff000102030405060708090a0b0c0d0e0f";

/// The SQLite file-header magic, 16 bytes including the trailing NUL. A plaintext
/// database begins with it; a database the codec encrypted does not.
const SQLITE_MAGIC: &[u8; 16] = b"SQLite format 3\0";

/// Process-wide counter, so scratch directories never collide across parallel tests.
static COUNTER: AtomicUsize = AtomicUsize::new(0);

/// A fresh directory under the system temp directory, removed when dropped.
struct Scratch(PathBuf);

impl Scratch {
    /// Creates an empty directory whose name carries `tag`, this process id and a
    /// counter. A leftover from an earlier run that died before its cleanup is replaced.
    fn new(tag: &str) -> Scratch {
        let dir = std::env::temp_dir().join(format!(
            "estate-sqlcipher-engine-{tag}-{}-{}",
            std::process::id(),
            COUNTER.fetch_add(1, Ordering::SeqCst)
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).expect("create the scratch directory");
        Scratch(dir)
    }

    /// The path of a file named `name` inside the directory.
    fn file(&self, name: &str) -> PathBuf {
        self.0.join(name)
    }
}

impl Drop for Scratch {
    /// Removes the directory and everything in it. Every connection a test opened
    /// has dropped by now, because `Scratch` is declared before them.
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// Runs `sql` on `conn` and returns the first column of the first row as text.
/// A statement that does not answer panics: on the linked engine every query
/// used here must return a row.
fn first_text(conn: &Connection, sql: &str) -> String {
    conn.query_row(sql, [], |row| row.get::<_, String>(0))
        .unwrap_or_else(|e| panic!("`{sql}` must answer on the linked engine: {e}"))
}

/// Opens `path` and keys it with the raw key `key_hex`. The key is a 64-digit hex
/// literal written by this file, so interpolating it into the PRAGMA cannot carry a
/// quote.
fn open_keyed(path: &Path, key_hex: &str) -> Connection {
    let conn = estate_encryption::sqlite_open_v2(path, rusqlite::OpenFlags::default())
        .expect("SQLite initialization succeeds")
        .expect("open the keyed database file");
    conn.execute_batch(&format!("PRAGMA key = \"x'{key_hex}'\";"))
        .expect("PRAGMA key must be accepted by the linked engine");
    conn
}

/// `PRAGMA cipher_version` on an in-memory connection must return the vendored
/// SQLCipher codec version. A plain SQLite build answers no row for this PRAGMA,
/// so a missing answer also fails here.
#[test]
fn memory_connection_reports_sqlcipher_4_16_0_community() {
    let conn = estate_encryption::sqlite_open_v2(":memory:", rusqlite::OpenFlags::default())
        .expect("SQLite initialization succeeds")
        .expect("open :memory: connection");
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
    let conn = estate_encryption::sqlite_open_v2(":memory:", rusqlite::OpenFlags::default())
        .expect("SQLite initialization succeeds")
        .expect("open :memory: connection");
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

/// `rusqlite::version_number()` reports `sqlite3_libversion_number()`. It must be
/// 3_053_001 (3.53.1), and it must equal `SQLITE_VERSION_FLOOR`: the floor is the
/// linked version, so the engine and the constant move together. The linked-version
/// assertion comes first so a wrong engine is reported as a wrong engine, not as a
/// stale constant.
#[test]
fn rusqlite_version_number_is_3_053_001_and_equals_the_floor() {
    let linked = rusqlite::version_number();
    assert_eq!(
        linked, EXPECTED_SQLITE_VERSION_NUMBER,
        "rusqlite::version_number() (sqlite3_libversion_number) must be 3053001 (3.53.1; \
         the Rust port links the vendored copy at packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c)"
    );
    assert_eq!(
        SQLITE_VERSION_FLOOR, linked,
        "estate_encryption::SQLITE_VERSION_FLOOR must equal the linked SQLite version number: \
         the floor is the version the gate was run against"
    );
}

/// A keyed file database must be served by the pinned engine and must actually be
/// encrypted by it. The test keys a new file with a raw 32-byte key, writes a row,
/// closes the connection, and checks three things: the file does not begin with the
/// plaintext SQLite magic (the codec ran), a reopen with the same key reads the row
/// back and reports the pinned cipher and SQLite versions, and a reopen with a
/// different key cannot read the file. A build that reports the right strings but
/// ships no working codec fails the first or third check.
///
/// The scratch directory is declared first, so it is removed after every connection
/// has dropped.
#[test]
fn keyed_file_database_is_encrypted_and_reports_sqlcipher_4_16_0_and_sqlite_3_53_1() {
    let dir = Scratch::new("keyed-file");
    let path = dir.file("estate.sqlite");

    {
        let conn = open_keyed(&path, RAW_KEY_HEX);
        conn.execute_batch(
            "CREATE TABLE probe(id INTEGER PRIMARY KEY, label TEXT NOT NULL); \
             INSERT INTO probe(id, label) VALUES (1, 'engine-identity');",
        )
        .expect("write a row through the keyed connection");
    }

    // The whole file is read because it is a few pages at most; only its first 16 bytes
    // are compared.
    let file_bytes = std::fs::read(&path).expect("read the database file");
    assert!(
        file_bytes.len() >= SQLITE_MAGIC.len(),
        "the keyed file must hold at least one page, got {} bytes",
        file_bytes.len()
    );
    assert_ne!(
        &file_bytes[..SQLITE_MAGIC.len()],
        SQLITE_MAGIC,
        "a keyed database must not begin with the plaintext SQLite magic: the codec is not encrypting"
    );

    let conn = open_keyed(&path, RAW_KEY_HEX);
    let label: String = conn
        .query_row("SELECT label FROM probe WHERE id = 1", [], |row| row.get(0))
        .expect("the row written under the key must read back under the same key");
    assert_eq!(label, "engine-identity");

    let cipher = first_text(&conn, "PRAGMA cipher_version");
    assert_eq!(
        cipher, EXPECTED_CIPHER_VERSION,
        "PRAGMA cipher_version on a keyed file must be \"4.16.0 community\" (the Rust port \
         links the vendored copy at packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c)"
    );
    let sqlite = first_text(&conn, "SELECT sqlite_version()");
    assert_eq!(
        sqlite, EXPECTED_SQLITE_VERSION,
        "sqlite_version() on a keyed file must be \"3.53.1\" (SQLITE_VERSION of the vendored \
         copy at packages/libs/SQLCipher/Sources/SQLCipher/sqlite3.c)"
    );
    drop(conn);

    // The wrong key is accepted by PRAGMA key (SQLCipher checks it on first read), so
    // the failure shows at the first query against the schema.
    let wrong = open_keyed(&path, WRONG_KEY_HEX);
    let outcome = wrong.query_row("SELECT count(*) FROM sqlite_master", [], |row| row.get::<_, i64>(0));
    assert!(
        outcome.is_err(),
        "a key that did not write the file must not read it, but the schema query answered {outcome:?}"
    );
}
