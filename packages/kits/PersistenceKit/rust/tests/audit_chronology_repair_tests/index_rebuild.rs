//! Repair of stale or missing chronological indexes and zero-sentinel or NULL component rows.

use persistence_kit::{AuditChronologyRepairReport, Storage};

use super::estate_support::{
    Seeded, assert_chronology_healthy, assert_cursor_pages, assert_reads_back, fixture_seeded,
    healthy_estate, historical_estate,
};
use super::observer_support::Observer;
use super::probe_support::{covering, integrity, literal_entries, stored};
use super::row_support::{Stored, at, event_at, expected_stored, insert_stored, packed};
use super::support::{
    CHRONO, CHRONO_DDL, INDEXES, LEGACY_TABLE, REPAIR_NOW_MS, ROW_CHRONO, ROW_CHRONO_COLUMNS,
    ROW_CHRONO_DDL, TempDb, add_components, audit_schema, copy_historical_fixture, dqs_off, raw,
    storage_at,
};

#[test]
fn historical_partial_backfill_repairs_zero_sentinel_rows_and_rebuilds_chrono_indexes() {
    // The stale index is the cause. Its entries are literal text, so `integrity_check` fails and the
    // covering projection shows 'physical_time' where a time belongs. The three legacy rows are the
    // partial backfill's misses. The repair restores them and rebuilds both indexes, and it reports
    // exactly that. The second call finds nothing and writes nothing.
    let db = TempDb::new("historical");
    let seeded = historical_estate(&db.0);

    {
        let conn = raw(&db.0);
        assert_ne!(integrity(&conn), "ok", "literal index entries must fail integrity_check");
        for (index, columns) in INDEXES {
            assert!(covering(&conn, index, columns), "{index} must be read as a covering projection");
            assert_eq!(literal_entries(&conn, index), 3, "{index} holds the literal entries of the three missed rows");
        }
    }

    let storage = storage_at(&db.0);
    let report = storage.repair_audit_chronology(REPAIR_NOW_MS).expect("repair the historical estate");
    assert_eq!(
        report,
        AuditChronologyRepairReport {
            rows_repaired: 3,
            rebuilt_indexes: vec![CHRONO.to_owned(), ROW_CHRONO.to_owned()],
        }
    );
    assert_chronology_healthy(&db.0);
    assert_reads_back(&storage, &seeded);
    assert_cursor_pages(&storage, &seeded);

    let observer = Observer::open(&db.0);
    let (data, schema) = (observer.data_version(), observer.schema_version());
    #[cfg(feature = "test-support")]
    let changes = storage.repair_connection_total_changes();
    let again = storage.repair_audit_chronology(REPAIR_NOW_MS).expect("second repair");
    assert_eq!(again, AuditChronologyRepairReport { rows_repaired: 0, rebuilt_indexes: Vec::new() });
    #[cfg(feature = "test-support")]
    assert_eq!(storage.repair_connection_total_changes(), changes, "the repeated repair changes no row");
    assert_eq!(
        (observer.data_version(), observer.schema_version()),
        (data, schema),
        "a repeated repair commits nothing"
    );
}

#[test]
fn real_sql_null_components_recover_the_whole_tuple() {
    // Each row holds a real SQL NULL in one component, with a nonzero packed hlc or a zero one. The
    // repair restores the whole tuple from the packed hlc through the shipped decoding. The indexes are
    // built after the columns exist, so their NULL entries already match the table and no index is
    // rebuilt. The physical times are below 2^40, the range `HLC::packed` keeps exactly.
    let db = TempDb::new("nulls");
    let conn = raw(&db.0);
    conn.execute_batch(LEGACY_TABLE).expect("legacy audit table");
    add_components(&conn, true);
    conn.execute_batch(CHRONO_DDL).expect("chrono index");
    conn.execute_batch(ROW_CHRONO_DDL).expect("row chrono index");
    let cases = [
        (Stored { hlc: Some(packed(at(1_000_000_000, 3, 2))), physical: None, logical: Some(3), node: Some(2) }, at(1_000_000_000, 3, 2)),
        (Stored { hlc: Some(packed(at(5, 9, 4))), physical: Some(5), logical: None, node: Some(4) }, at(5, 9, 4)),
        (Stored { hlc: Some(packed(at(6, 1, -3))), physical: Some(6), logical: Some(1), node: None }, at(6, 1, -3)),
        (Stored { hlc: Some(0), physical: None, logical: Some(0), node: Some(0) }, at(0, 0, 0)),
        (Stored { hlc: Some(0), physical: Some(0), logical: None, node: Some(0) }, at(0, 0, 0)),
        (Stored { hlc: Some(0), physical: Some(0), logical: Some(0), node: None }, at(0, 0, 0)),
    ];
    let seeded: Vec<Seeded> = cases
        .iter()
        .map(|&(s, expect)| {
            let (event, row) = insert_stored(&conn, s);
            Seeded { event, row, hlc: expect }
        })
        .collect();
    drop(conn);

    let storage = storage_at(&db.0);
    assert_eq!(
        storage.repair_audit_chronology(REPAIR_NOW_MS).expect("repair the NULL components"),
        AuditChronologyRepairReport { rows_repaired: 6, rebuilt_indexes: Vec::new() }
    );
    let conn = raw(&db.0);
    for s in &seeded {
        assert_eq!(stored(&conn, s.event), expected_stored(s.hlc), "whole tuple restored for {}", s.event);
    }
    drop(conn);
    assert_chronology_healthy(&db.0);
    assert_reads_back(&storage, &seeded);
}

#[test]
fn complete_full_width_and_physical_zero_tuples_are_preserved() {
    // The intact tuples must come through the repair byte for byte: a modern full-width tuple, a
    // physical-zero tuple whose logical and node fields are full width (so it is not a sentinel), and a
    // complete packed-zero tuple. One legacy sentinel row makes the repair do real work, so the
    // preservation is measured against a repair that wrote.
    let db = TempDb::new("intact");
    let conn = copy_historical_fixture(&db.0, "SENTINEL_RUST");
    let mut seeded = fixture_seeded("SENTINEL_RUST", &[at(1_000_000_000, 0, 1)]);
    for h in [at(1_790_000_000_000, 65_535, 127), at(0, 65_535, 127), at(0, 0, 0)] {
        let (event, row) = insert_stored(&conn, Stored::of(h));
        seeded.push(Seeded { event, row, hlc: h });
    }
    drop(conn);

    let storage = storage_at(&db.0);
    assert_eq!(
        storage.repair_audit_chronology(REPAIR_NOW_MS).expect("repair"),
        AuditChronologyRepairReport {
            rows_repaired: 1,
            rebuilt_indexes: vec![CHRONO.to_owned(), ROW_CHRONO.to_owned()],
        }
    );
    let conn = raw(&db.0);
    for s in &seeded[1..] {
        assert_eq!(stored(&conn, s.event), expected_stored(s.hlc), "intact tuple unchanged for {}", s.event);
    }
    drop(conn);
    assert_chronology_healthy(&db.0);
    assert_reads_back(&storage, &seeded);
}

#[test]
fn healthy_repair_is_no_op_with_no_writes() {
    // A healthy estate from the ordinary open path. It includes a physical-zero tuple with nonzero logical
    // and node fields, which is a legitimate tuple and not a sentinel. The repair finds nothing: no row
    // write, no index rebuild, no DDL. The repair connection's total_changes does not move, and an
    // independent observer sees no commit.
    let db = TempDb::new("healthy");
    let storage = storage_at(&db.0);
    storage.open(&audit_schema()).expect("ordinary open of a fresh estate");
    storage
        .audit_log()
        .append_batch(vec![
            event_at(at(1_790_000_000_000, 65_535, 127)),
            event_at(at(0, 9, 3)),
            event_at(at(0, 0, 0)),
        ])
        .expect("append");
    let observer = Observer::open(&db.0);
    let (data, schema) = (observer.data_version(), observer.schema_version());
    #[cfg(feature = "test-support")]
    let changes = storage.repair_connection_total_changes();
    for _ in 0..2 {
        assert_eq!(
            storage.repair_audit_chronology(REPAIR_NOW_MS).expect("repair a healthy estate"),
            AuditChronologyRepairReport { rows_repaired: 0, rebuilt_indexes: Vec::new() }
        );
    }
    #[cfg(feature = "test-support")]
    assert_eq!(storage.repair_connection_total_changes(), changes, "the repair changes no row");
    assert_eq!(
        (observer.data_version(), observer.schema_version()),
        (data, schema),
        "the repair commits nothing"
    );
}

#[test]
fn one_stale_index_reports_only_that_index() {
    // The row index is built while the components are absent, so its entries are literal. The two rows
    // present then hold packed-zero tuples, which are intact, so no row is repaired. The chronological
    // index is built after the columns exist and is correct. The report names only the row index.
    let db = TempDb::new("one_stale");
    let conn = copy_historical_fixture(&db.0, "STALE_ROW_RUST");
    let seeded = fixture_seeded("STALE_ROW_RUST", &[
        at(0, 0, 0), at(0, 0, 0), at(1_790_000_000_000, 7, 1),
    ]);
    assert_eq!(literal_entries(&conn, ROW_CHRONO), 2, "the row index holds the literal entries");
    assert_eq!(literal_entries(&conn, CHRONO), 0, "the chronological index is correct");
    drop(conn);

    let storage = storage_at(&db.0);
    assert_eq!(
        storage.repair_audit_chronology(REPAIR_NOW_MS).expect("repair"),
        AuditChronologyRepairReport { rows_repaired: 0, rebuilt_indexes: vec![ROW_CHRONO.to_owned()] }
    );
    assert_chronology_healthy(&db.0);
    assert_reads_back(&storage, &seeded);
}

#[test]
fn row_only_damage_leaves_indexes_untouched_and_counts_rows() {
    // Both indexes are built after the columns exist and then receive the rows, so their entries are the
    // zero components the damaged rows hold. The index is therefore correct and must not be rebuilt. The
    // two sentinel rows are restored and counted, and the intact row is left alone.
    let db = TempDb::new("row_only");
    let conn = raw(&db.0);
    conn.execute_batch(LEGACY_TABLE).expect("legacy audit table");
    add_components(&conn, false);
    conn.execute_batch(CHRONO_DDL).expect("chrono index");
    conn.execute_batch(ROW_CHRONO_DDL).expect("row chrono index");
    dqs_off(&conn);
    let mut seeded = Vec::new();
    for h in [at(1_000_000_000, 0, 1), at(0, 4, 0)] {
        let (event, row) = insert_stored(&conn, Stored { hlc: Some(packed(h)), physical: Some(0), logical: Some(0), node: Some(0) });
        seeded.push(Seeded { event, row, hlc: h });
    }
    let intact = at(1_790_000_000_000, 7, 1);
    let (event, row) = insert_stored(&conn, Stored::of(intact));
    seeded.push(Seeded { event, row, hlc: intact });
    drop(conn);

    let storage = storage_at(&db.0);
    assert_eq!(
        storage.repair_audit_chronology(REPAIR_NOW_MS).expect("repair"),
        AuditChronologyRepairReport { rows_repaired: 2, rebuilt_indexes: Vec::new() }
    );
    assert_chronology_healthy(&db.0);
    assert_reads_back(&storage, &seeded);
}

#[test]
fn missing_chrono_index_is_recreated_and_reported() {
    // A missing index is rebuilt from the shipped DDL and named in `rebuilt_indexes`.
    // The rows are healthy, so no row is repaired.
    let db = TempDb::new("missing");
    let seeded = healthy_estate(&db.0);
    raw(&db.0)
        .execute_batch(r#"DROP INDEX "_storagekit_audit_chrono""#)
        .expect("drop the chronological index");

    let storage = storage_at(&db.0);
    assert_eq!(
        storage.repair_audit_chronology(REPAIR_NOW_MS).expect("repair"),
        AuditChronologyRepairReport { rows_repaired: 0, rebuilt_indexes: vec![CHRONO.to_owned()] }
    );
    assert_chronology_healthy(&db.0);
    assert_reads_back(&storage, &seeded);
}

#[test]
fn structurally_wrong_index_is_rebuilt() {
    // The row index is recreated over (row_id, physical_time) only. The detector rejects its key shape
    // before comparing entries, then rebuilds the index from the shipped DDL.
    let db = TempDb::new("wrong_shape");
    let seeded = healthy_estate(&db.0);
    let conn = raw(&db.0);
    conn.execute_batch(
        r#"DROP INDEX "_storagekit_audit_row_chrono";
           CREATE INDEX "_storagekit_audit_row_chrono" ON "_storagekit_audit" ("row_id", "physical_time")"#,
    )
    .expect("recreate the row index with the wrong columns");
    assert!(!covering(&conn, ROW_CHRONO, ROW_CHRONO_COLUMNS), "the wrong index is not a covering scan");
    drop(conn);

    let storage = storage_at(&db.0);
    assert_eq!(
        storage.repair_audit_chronology(REPAIR_NOW_MS).expect("repair"),
        AuditChronologyRepairReport { rows_repaired: 0, rebuilt_indexes: vec![ROW_CHRONO.to_owned()] }
    );
    assert_chronology_healthy(&db.0);
    assert_reads_back(&storage, &seeded);
}
