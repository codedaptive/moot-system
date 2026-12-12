extern crate sqlcipher;

#[test]
fn linked_sqlite_version_number_matches_vendored() {
    let _engine = crate::conformance::open_gated(":memory:");
    let declared =
        crate::vendored_define::vendored_define("include/sqlite3.h", "SQLITE_VERSION_NUMBER");
    let expected: i32 = declared
        .parse()
        .unwrap_or_else(|err| panic!("SQLITE_VERSION_NUMBER {declared:?} is not a number: {err}"));
    assert_eq!(
        rusqlite::version_number(),
        expected,
        "the linked SQLite is not the vendored {expected}: a bundled* rusqlite feature in the crate \
         graph links libsqlite3-sys's own engine instead of the vendored SQLCipher"
    );
}

#[test]
fn linked_sqlcipher_cipher_version_matches_vendored() {
    let expected = crate::vendored_define::vendored_define("sqlite3.c", "CIPHER_VERSION_NUMBER");
    let conn = crate::conformance::open_gated(":memory:");
    let cipher_version: Option<String> = conn
        .query_row("PRAGMA cipher_version", [], |row| row.get(0))
        .expect("PRAGMA cipher_version must return a row: the linked engine is not SQLCipher");
    let cipher_version = cipher_version.expect("PRAGMA cipher_version returned NULL");
    assert!(
        cipher_version.starts_with(&expected),
        "the linked SQLCipher reports {cipher_version:?}, not a vendored {expected} build: a \
         bundled* rusqlite feature in the crate graph links libsqlite3-sys's own SQLCipher"
    );
}
