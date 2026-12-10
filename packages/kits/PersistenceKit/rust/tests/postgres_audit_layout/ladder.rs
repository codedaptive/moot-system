//! The packed layout is refused at open; the audit-layout ladder converts it.

use crate::common;
use common::TestDatabase;
use persistence_kit::schema::SchemaOperation;
use persistence_kit::{audit_layout_ladder, AuditEvent, Storage, AUDIT_LAYOUT_KIT_ID};
use substrate_types::hlc::HLC;
use uuid::Uuid;
use super::support::*;
use super::support_packed::*;

// slow: live PostgreSQL test: it creates two databases of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn packed_layout_audit_table_is_refused_at_open_and_left_unchanged() {
    let Some(db) = TestDatabase::from_env("packed_layout_audit_table_is_refused_at_open_and_left_unchanged") else {
        return;
    };
    let mut admin = raw(&db);
    make_packed_layout(&mut admin,&legacy_event());
    let before = audit_columns(&mut admin);
    let s = storage(&db);
    refuses_with_fix_it(s.open(&schema()));
    refuses_with_fix_it(s.migrate(&schema()));
    s.close().unwrap();
    assert_eq!(audit_columns(&mut admin), before, "a refused open must not touch the table");

    // A table without a `reason` column: the refused open must not add one.
    let Some(old) = TestDatabase::from_env("packed_layout_audit_table_is_refused_at_open_and_left_unchanged") else {
        return;
    };
    let mut old_admin = raw(&old);
    make_packed_layout_with(&mut old_admin, &AuditEvent { reason: None, ..legacy_event() }, false);
    let before = audit_columns(&mut old_admin);
    let s = storage(&old);
    refuses_with_fix_it(s.open(&schema()));
    s.close().unwrap();
    assert_eq!(audit_columns(&mut old_admin), before, "a refused open must not add columns either");
}

// slow: live PostgreSQL test: it creates two databases of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn audit_layout_ladder_converts_a_packed_layout_table_keeping_its_rows() {
    let Some(db) = TestDatabase::from_env("audit_layout_ladder_converts_a_packed_layout_table_keeping_its_rows") else {
        return;
    };
    let event = legacy_event();
    let mut admin = raw(&db);
    make_packed_layout(&mut admin,&event);
    let s = storage(&db);
    s.migrate(&audit_layout_ladder()).expect("the ladder converts the table");
    assert_eq!(s.current_schema_version_for(AUDIT_LAYOUT_KIT_ID).unwrap(), 1);

    let columns = audit_columns(&mut admin);
    let names: Vec<&str> = columns.iter().map(|(n, _)| n.as_str()).collect();
    for expected in [
        "event_id", "hlc", "physical_time", "logical_count", "node_id", "estate_uuid", "row_id", "verb",
        "before_adjective", "before_operational", "before_provenance", "after_adjective",
        "after_operational", "after_provenance", "before_lattice_anchor", "after_lattice_anchor",
        "before_lattice_qid", "after_lattice_qid", "actor", "reason",
    ] {
        assert!(names.contains(&expected), "converted table lacks {expected}: {names:?}");
    }
    assert_eq!(names.len(), 20, "no column left over from the packed layout: {names:?}");
    for id in ["event_id", "estate_uuid", "row_id"] {
        let ty = &columns.iter().find(|(n, _)| n == id).unwrap().1;
        assert_eq!(ty, "text", "{id} is TEXT after the conversion");
    }
    assert_eq!(
        audit_indexes(&mut admin),
        vec!["_storagekit_audit_chrono", "_storagekit_audit_pkey", "_storagekit_audit_row_chrono"],
    );
    // The converted table equals one this port creates fresh: every column's
    // type, nullability and default, and every index definition.
    let fresh = TestDatabase::create(&common::pg_base_url("fresh layout").expect("base url"));
    let f = storage(&fresh);
    f.open(&schema()).expect("open a fresh estate");
    f.close().unwrap();
    let mut fresh_admin = raw(&fresh);
    assert_eq!(audit_column_definitions(&mut admin), audit_column_definitions(&mut fresh_admin));
    assert_eq!(audit_index_definitions(&mut admin), audit_index_definitions(&mut fresh_admin));

    s.open(&schema()).expect("the converted estate opens");
    let events = s.audit_log().events_for_row(event.row_id).unwrap();
    assert_eq!(fields(&events), fields(std::slice::from_ref(&event)), "the converted row reads back field for field");

    let later = AuditEvent {
        event_id: Uuid::new_v4(),
        hlc: HLC { physical_time: 1_000_000_000_124, logical_count: 0, node_id: 1 },
        actor: "converted-layout-row".into(),
        reason: None,
        ..event.clone()
    };
    s.audit_log().append(later.clone()).unwrap();
    assert_eq!(fields(&s.audit_log().iterate(Some(event.hlc), None, 10).unwrap()), fields(std::slice::from_ref(&later)));
    assert_eq!(fields(&s.audit_log().events_for_row(event.row_id).unwrap()), fields(&[event, later]));
    s.close().unwrap();
}

/// A legacy `hlc_packed` table without a `reason` column converts too: the
/// hop adds the column, and its row reads back with no reason.
// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn audit_layout_ladder_converts_a_table_without_reason() {
    let Some(db) = TestDatabase::from_env("audit_layout_ladder_converts_a_table_without_reason") else {
        return;
    };
    let event = AuditEvent { reason: None, ..legacy_event() };
    let mut admin = raw(&db);
    make_packed_layout_with(&mut admin, &event, false);
    let s = storage(&db);
    s.migrate(&audit_layout_ladder()).expect("the ladder converts the table");
    assert!(
        audit_columns(&mut admin).contains(&("reason".to_string(), "text".to_string())),
        "the hop itself adds reason, before any other open"
    );
    s.open(&schema()).expect("the converted estate opens");
    assert_eq!(fields(&s.audit_log().events_for_row(event.row_id).unwrap()), fields(&[event]));
    s.close().unwrap();
}

// slow: live PostgreSQL test: it creates a database of its own on the test server, and each new connection incurs a SCRAM login on a SCRAM-configured server.
#[test]
fn audit_layout_ladder_is_a_no_op_on_the_current_layout() {
    let Some(db) = TestDatabase::from_env("audit_layout_ladder_is_a_no_op_on_the_current_layout") else {
        return;
    };
    let mut admin = raw(&db);
    let s = storage(&db);
    s.open(&schema()).unwrap();
    let event =AuditEvent { actor: "rust".into(), ..legacy_event() };
    s.audit_log().append(event.clone()).unwrap();
    let columns = audit_columns(&mut admin);
    s.migrate(&audit_layout_ladder()).expect("ladder on the current layout");
    s.migrate(&audit_layout_ladder()).expect("ladder again");
    assert_eq!(s.current_schema_version_for(AUDIT_LAYOUT_KIT_ID).unwrap(), 1);
    assert_eq!(audit_columns(&mut admin), columns);
    assert_eq!(fields(&s.audit_log().events_for_row(event.row_id).unwrap()), fields(&[event]));
    s.close().unwrap();
}

/// The ladder's one hop carries the shared conversion text. The Swift port's
/// `PostgreSQLStorage.auditLayoutLadder()` reads the same fixture and must
/// match it, so both ports convert with identical SQL (PERSISTENCEKIT_SPEC
/// B-10, the parity gate). Rule for the fixture: one trailing newline, if the
/// file ends with one, is not part of the SQL and is dropped; nothing else is
/// trimmed or normalised. Pure: no server.
#[test]
fn audit_layout_ladder_hop_text_is_the_shared_fixture() {
    let ladder = audit_layout_ladder();
    assert_eq!(ladder.kit_id, AUDIT_LAYOUT_KIT_ID);
    assert_eq!(ladder.version, 1);
    assert!(ladder.tables.is_empty(), "the ladder declares no tables");
    assert_eq!(ladder.migrations.len(), 1, "one hop, 0 -> 1");
    let migration = &ladder.migrations[0];
    assert_eq!((migration.from_version, migration.to_version), (0, 1));
    assert_eq!(migration.operations.len(), 1, "the hop is one operation");
    let SchemaOperation::Custom { sqlite, postgresql } = &migration.operations[0] else {
        panic!("the hop is a Custom operation, got {:?}", migration.operations[0]);
    };
    assert_eq!(sqlite, &None, "the hop runs nothing on SQLite");
    let text = postgresql.as_deref().expect("the hop carries PostgreSQL text");
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../Tests/Conformance/postgres_audit_layout_conversion.sql");
    let fixture = std::fs::read_to_string(path).expect("shared fixture");
    let expected = fixture.strip_suffix('\n').unwrap_or(&fixture);
    assert_eq!(text, expected, "the hop's SQL is the shared fixture, byte for byte");
}
