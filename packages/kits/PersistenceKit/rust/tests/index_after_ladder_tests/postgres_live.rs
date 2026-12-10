//! PostgreSQL: an index added to a current estate is created on reopen.

use super::*;

// ── PostgreSQL ──────────────────────────────────────────────────────────────

/// On PostgreSQL the reopen that first declares an index runs at the current
/// version, with no hop left to apply. The version check that returns early
/// there must come after index creation, so the index exists after that open.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn postgres_index_added_to_a_current_estate_is_created_on_reopen() {
    let Some(db) = TestDatabase::from_env("postgres_index_added_to_a_current_estate_is_created_on_reopen") else {
        return;
    };
    pg_reset(&db);

    open_pg(&db, &v1()).close().expect("close v1");
    open_pg(&db, &v2(false)).close().expect("close v2 without the index");
    open_pg(&db, &v2(true)).close().expect("close reopened v2");

    let mut client = postgres::Client::connect(&db, postgres::NoTls).expect("raw client");
    let defs = pg_index_defs(&mut client);
    assert_eq!(defs.len(), 1, "the index declared on reopen must exist after that open: {defs:?}");
    assert!(defs[0].contains("operational_bitmap"), "index definition: {}", defs[0]);
    assert!(pg_has_column(&mut client, "operational_bitmap"));
}
