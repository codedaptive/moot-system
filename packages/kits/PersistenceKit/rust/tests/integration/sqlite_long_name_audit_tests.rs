use crate::audit_table_exists_tests::schema;
use crate::common::ScratchDir;
use persistence_kit::{AuditEvent, BackendConfiguration, EstateConfiguration, SqliteStorage, Storage};
use substrate_types::hlc::HLC;
use uuid::Uuid;

const ESTATE: &str = "00000000-0000-0000-0000-000000000001";
const ROW: &str = "00000000-0000-0000-0000-000000000002";

fn legacy_file(path: &str, version: u8) {
    let db = rusqlite::Connection::open(path).unwrap();
    let qids = if version >= 3 { "\"before_lattice_qid\" INTEGER, \"after_lattice_qid\" INTEGER NOT NULL DEFAULT 0," } else { "" };
    let reason = if version >= 2 { "\"reason\" TEXT," } else { "" };
    db.execute_batch(&format!(r#"
CREATE TABLE IF NOT EXISTS "_storagekit_audit" (
  "event_id" TEXT NOT NULL, "hlc" INTEGER NOT NULL,
  "physical_time" INTEGER NOT NULL, "logical_count" INTEGER NOT NULL, "node_id" INTEGER NOT NULL,
  "estate_uuid" TEXT NOT NULL, "row_id" TEXT NOT NULL, "verb" TEXT NOT NULL,
  "before_adjective" INTEGER, "before_operational" INTEGER, "before_provenance" INTEGER,
  "after_adjective" INTEGER NOT NULL, "after_operational" INTEGER NOT NULL,
  "after_provenance" INTEGER NOT NULL, "before_lattice_anchor" INTEGER,
  "after_lattice_anchor" INTEGER NOT NULL, {qids} "actor" TEXT NOT NULL, {reason}
  PRIMARY KEY ("event_id", "hlc")
);
CREATE INDEX IF NOT EXISTS "_storagekit_audit_row_hlc" ON "_storagekit_audit" ("row_id", "hlc");
"#)).unwrap();
    db.execute_batch(r#"
INSERT INTO _storagekit_audit (event_id,hlc,physical_time,logical_count,node_id,estate_uuid,row_id,verb,
 before_adjective,before_operational,before_provenance,after_adjective,after_operational,after_provenance,
 before_lattice_anchor,after_lattice_anchor,actor) VALUES
 ('00000000-0000-0000-0000-000000000011',(1<<56)|(1<<40)|100,100,1,1,
 '00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002',
 'create',NULL,NULL,NULL,11,12,13,NULL,14,'alice'),
 ('00000000-0000-0000-0000-000000000012',(2<<56)|(2<<40)|200,200,2,2,
 '00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002',
 'update',21,22,23,24,25,26,27,28,'bob');
"#).unwrap();
    if version >= 2 { db.execute_batch("UPDATE _storagekit_audit SET reason='because' WHERE verb='update'").unwrap(); }
    if version >= 3 {
        db.execute_batch("UPDATE _storagekit_audit SET after_lattice_qid=31 WHERE verb='create';\
                          UPDATE _storagekit_audit SET before_lattice_qid=32, after_lattice_qid=33 WHERE verb='update';").unwrap();
    }
}

fn assert_event(actual: &AuditEvent, expected: &AuditEvent) {
    assert_eq!((actual.event_id, actual.estate_uuid, actual.row_id), (expected.event_id, expected.estate_uuid, expected.row_id));
    assert_eq!((actual.hlc.physical_time, actual.hlc.logical_count, actual.hlc.node_id),
               (expected.hlc.physical_time, expected.hlc.logical_count, expected.hlc.node_id));
    assert_eq!((&actual.verb, &actual.actor, &actual.reason), (&expected.verb, &expected.actor, &expected.reason));
    assert_eq!((actual.before_adjective, actual.before_operational, actual.before_provenance),
               (expected.before_adjective, expected.before_operational, expected.before_provenance));
    assert_eq!((actual.after_adjective, actual.after_operational, actual.after_provenance),
               (expected.after_adjective, expected.after_operational, expected.after_provenance));
    assert_eq!((actual.before_lattice_anchor, actual.after_lattice_anchor, actual.before_lattice_qid, actual.after_lattice_qid),
               (expected.before_lattice_anchor, expected.after_lattice_anchor, expected.before_lattice_qid, expected.after_lattice_qid));
}

fn exercise(version: u8, migrate: bool) {
    let scratch = ScratchDir::new("long_name_audit");
    let path = scratch.file("estate.sqlite");
    legacy_file(&path, version);
    let estate = Uuid::parse_str(ESTATE).unwrap();
    let row = Uuid::parse_str(ROW).unwrap();
    let storage = SqliteStorage::new(EstateConfiguration::new(estate,
        BackendConfiguration::Sqlite { path, busy_timeout_secs: 5.0 })).unwrap();
    if migrate { storage.migrate(&schema()).expect("migrate legacy audit table"); }
    else { storage.open(&schema()).expect("open legacy audit table"); }
    let audit = storage.audit_log();
    let events = audit.events_for_row(row).expect("read legacy audit rows");
    assert_eq!(events.len(), 2);
    let first = AuditEvent {
        event_id: Uuid::parse_str("00000000-0000-0000-0000-000000000011").unwrap(), estate_uuid: estate, row_id: row,
        hlc: HLC { physical_time: 100, logical_count: 1, node_id: 1 }, verb: "create".into(),
        before_adjective: None, before_operational: None, before_provenance: None,
        after_adjective: 11, after_operational: 12, after_provenance: 13,
        before_lattice_anchor: None, after_lattice_anchor: 14, before_lattice_qid: None,
        after_lattice_qid: if version == 3 { 31 } else { 0 }, actor: "alice".into(), reason: None,
    };
    let second = AuditEvent {
        event_id: Uuid::parse_str("00000000-0000-0000-0000-000000000012").unwrap(), estate_uuid: estate, row_id: row,
        hlc: HLC { physical_time: 200, logical_count: 2, node_id: 2 }, verb: "update".into(),
        before_adjective: Some(21), before_operational: Some(22), before_provenance: Some(23),
        after_adjective: 24, after_operational: 25, after_provenance: 26,
        before_lattice_anchor: Some(27), after_lattice_anchor: 28,
        before_lattice_qid: if version == 3 { Some(32) } else { None },
        after_lattice_qid: if version == 3 { 33 } else { 0 }, actor: "bob".into(),
        reason: if version >= 2 { Some("because".into()) } else { None },
    };
    assert_event(&events[0], &first);
    assert_event(&events[1], &second);
    let appended = AuditEvent {
        event_id: Uuid::parse_str("00000000-0000-0000-0000-000000000013").unwrap(), estate_uuid: estate, row_id: row,
        hlc: HLC { physical_time: 300, logical_count: 3, node_id: 3 }, verb: "append".into(),
        before_adjective: Some(41), before_operational: Some(42), before_provenance: Some(43),
        after_adjective: 44, after_operational: 45, after_provenance: 46,
        before_lattice_anchor: Some(47), after_lattice_anchor: 48, before_lattice_qid: Some(49),
        after_lattice_qid: 50, actor: "carol".into(), reason: Some("new reason".into()),
    };
    audit.append(appended.clone()).expect("append to converted table");
    let events = audit.events_for_row(row).expect("read appended row");
    assert_eq!(events.len(), 3);
    assert_event(&events[0], &first);
    assert_event(&events[1], &second);
    assert_event(&events[2], &appended);
    storage.close().unwrap();
}

macro_rules! cases {
    ($( $name:ident: ($version:expr, $migrate:expr) ),* $(,)?) => {
        $(#[test] fn $name() { exercise($version, $migrate); })*
    };
}
cases! {
    open_v1: (1, false),
    open_v2: (2, false),
    open_v3: (3, false),
    migrate_v1: (1, true),
}
#[test]
fn failed_conversion_rolls_back_column_renames_and_preserves_rows() {
    let scratch = ScratchDir::new("audit_rollback");
    let path = scratch.file("estate.sqlite");
    legacy_file(&path, 1);
    let db = rusqlite::Connection::open(&path).unwrap();
    db.execute_batch("ALTER TABLE _storagekit_audit ADD COLUMN after_adj INTEGER; UPDATE _storagekit_audit SET after_adj=99;").unwrap();
    drop(db);
    let storage = SqliteStorage::new(EstateConfiguration::new(Uuid::parse_str(ESTATE).unwrap(),
        BackendConfiguration::Sqlite { path: path.clone(), busy_timeout_secs: 5.0 })).unwrap();
    let err = storage.open(&schema()).expect_err("conflicting column must refuse open");
    assert!(format!("{err:?}").contains("duplicate column name"), "{err:?}");
    storage.close().unwrap();
    let db = rusqlite::Connection::open(path).unwrap();
    let mut info = db.prepare("PRAGMA table_info(_storagekit_audit)").unwrap();
    let columns: Vec<String> = info.query_map([], |row| row.get(1)).unwrap().collect::<Result<_, _>>().unwrap();
    for name in ["before_adjective", "before_operational", "before_provenance"] { assert!(columns.iter().any(|c| c == name), "missing {name}"); }
    for name in ["before_adj", "before_op", "before_pv"] { assert!(!columns.iter().any(|c| c == name), "unexpected {name}"); }
    let count: i64 = db.query_row("SELECT count(*) FROM _storagekit_audit", [], |r| r.get(0)).unwrap();
    assert_eq!(count, 2);
    let preserved: i64 = db.query_row(r#"SELECT count(*) FROM _storagekit_audit WHERE
      estate_uuid='00000000-0000-0000-0000-000000000001' AND row_id='00000000-0000-0000-0000-000000000002'
      AND after_adj=99 AND ((event_id='00000000-0000-0000-0000-000000000011' AND hlc=((1<<56)|(1<<40)|100)
      AND physical_time=100 AND logical_count=1 AND node_id=1 AND verb='create' AND actor='alice'
      AND before_adjective IS NULL AND before_operational IS NULL AND before_provenance IS NULL
      AND after_adjective=11 AND after_operational=12 AND after_provenance=13 AND before_lattice_anchor IS NULL AND after_lattice_anchor=14)
      OR (event_id='00000000-0000-0000-0000-000000000012' AND hlc=((2<<56)|(2<<40)|200)
      AND physical_time=200 AND logical_count=2 AND node_id=2 AND verb='update' AND actor='bob'
      AND before_adjective=21 AND before_operational=22 AND before_provenance=23
      AND after_adjective=24 AND after_operational=25 AND after_provenance=26 AND before_lattice_anchor=27 AND after_lattice_anchor=28))"#, [], |r| r.get(0)).unwrap();
    assert_eq!(preserved, 2);
}
