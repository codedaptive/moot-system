//! Legacy-layout repair: split and reason columns, invariant-column and bad-packed refusals, index drops.

use persistence_kit::{AuditChronologyRepairReport, StorageError};
use rusqlite::types::Value;
use rusqlite::params;
use substrate_types::hlc::HLC;

use super::estate_support::{Seeded, assert_chronology_healthy, assert_reads_back};
use super::legacy_estate_support::{assert_repeat_writes_nothing, pre_push1_estate};
use super::legacy_support::{
    HLC_DDL, HLC_INDEX, ROW_HLC_DDL, ROW_HLC_INDEX, applied_at, audit_index_names,
    legacy_without_reason, packed_value,
};
use super::observer_support::Observer;
use super::probe_support::stored;
use super::row_support::{Stored, at, expected_stored, insert_legacy, insert_stored, packed};
use super::support::{
    CHRONO_DDL, LEGACY_TABLE, REPAIR_NOW_MS, ROW_CHRONO_DDL, TempDb, add_components, raw,
    storage_at,
};

#[test]
fn push1_missing_split_subsets_recover_entire_tuple() {
    // Mask 0 is the complete layout: every split column is present, so each tuple is kept as stored, full width
    // included. It holds the damaged tuples below plus two modern ones with physical time 1_700_000_000_000_000,
    // past the 40 packed bits, one of them with logical and node fields past their packed widths. Masks 1 to 7
    // each name a nonempty subset of missing split columns. The surviving columns hold 9, which is wrong for every
    // row, so keeping them fails. Every row of such a table is incomplete, so each whole tuple comes from the
    // packed hlc through the 40/16/signed8 decoder. The damaged hlcs cover packed-zero, the node bounds -128 and
    // -3, and the packable full-width tuple (2^40-1, 65535, 127), which the decoder returns unchanged.
    const SPLIT: [&str; 3] = ["physical_time", "logical_count", "node_id"];
    let damaged = [
        at(1_000_000_000, 3, 2),
        at((1 << 40) - 1, 0xFFFF, 127),
        at(7, 0, -128),
        at(5, 1, -3),
        at(0, 0, 0),
    ];
    let complete: Vec<HLC> = damaged
        .into_iter()
        .chain([at(1_700_000_000_000_000, 7, 3), at(1_700_000_000_000_000, 70_000, 300)])
        .collect();
    for mask in 0u32..8 {
        let intact = mask == 0;
        let hlcs = if intact { complete.as_slice() } else { damaged.as_slice() };
        let present: Vec<&str> = (0..SPLIT.len()).filter(|&i| mask & (1 << i) == 0).map(|i| SPLIT[i]).collect();
        let db = TempDb::new(&format!("subset_{mask}"));
        let conn = raw(&db.0);
        conn.execute_batch(LEGACY_TABLE).expect("legacy audit table");
        for column in &present {
            conn.execute_batch(&format!(
                r#"ALTER TABLE "_storagekit_audit" ADD COLUMN "{column}" INTEGER NOT NULL DEFAULT 0"#
            ))
            .expect("add a surviving component");
        }
        let mut seeded = Vec::new();
        for &h in hlcs {
            let (event, row) = if intact {
                insert_stored(&conn, Stored::of(h))
            } else {
                let (event, row) = insert_legacy(&conn, Some(packed(h)));
                for column in &present {
                    conn.execute(
                        &format!(r#"UPDATE "_storagekit_audit" SET "{column}" = 9 WHERE "event_id" = ?1"#),
                        params![event.to_string()],
                    )
                    .expect("set a surviving component");
                }
                (event, row)
            };
            seeded.push(Seeded { event, row, hlc: h });
        }
        drop(conn);

        let storage = storage_at(&db.0);
        let repaired = storage.repair_audit_chronology(REPAIR_NOW_MS);
        let expected_repaired = if intact { 0 } else { hlcs.len() as i64 };
        assert!(
            matches!(&repaired, Ok(r) if r.rows_repaired == expected_repaired),
            "a complete table restores no row, and a table missing a split component restores every row (mask {mask}): {repaired:?}"
        );
        let observer = Observer::open(&db.0);
        let columns = observer.audit_columns();
        for column in SPLIT {
            assert!(columns.iter().any(|c| c == column), "{column} is added (mask {mask})");
        }
        let conn = raw(&db.0);
        for s in &seeded {
            assert_eq!(stored(&conn, s.event), expected_stored(s.hlc), "the whole tuple matches (mask {mask})");
        }
        drop(conn);
        assert_chronology_healthy(&db.0);
        assert_reads_back(&storage, &seeded);
    }
}

#[test]
fn push1_invariant_columns_refuse_before_mutation() {
    // event_id, hlc and row_id are required. A table missing any one is refused by name, and the refusal runs
    // before the repair adds a split column, drops an index, or writes. The renamed column stays renamed.
    for column in ["event_id", "hlc", "row_id"] {
        let db = TempDb::new(&format!("invariant_{column}"));
        let conn = raw(&db.0);
        conn.execute_batch(LEGACY_TABLE).expect("legacy audit table");
        insert_legacy(&conn, Some(packed(at(1_000_000_000, 0, 1))));
        conn.execute_batch(&format!(r#"ALTER TABLE "_storagekit_audit" RENAME COLUMN "{column}" TO "renamed_away""#))
            .expect("rename the invariant column away");
        drop(conn);

        let storage = storage_at(&db.0);
        let observer = Observer::open(&db.0);
        let (data, schema) = (observer.data_version(), observer.schema_version());
        let columns = observer.audit_columns();
        #[cfg(feature = "test-support")]
        let changes = storage.repair_connection_total_changes();
        let expected = format!("_storagekit_audit missing required columns: {column}");
        let err = storage.repair_audit_chronology(REPAIR_NOW_MS).expect_err("an invariant column is missing");
        assert!(
            matches!(&err, StorageError::InvalidQuery { detail } if detail == &expected),
            "the refusal names {column}: {err:?}"
        );
        assert_eq!(observer.audit_columns(), columns, "the refusal adds no column ({column})");
        #[cfg(feature = "test-support")]
        assert_eq!(storage.repair_connection_total_changes(), changes, "the repair connection changes no row");
        assert_eq!(observer.audit_rows(), 1, "the row is untouched ({column})");
        assert_eq!((observer.data_version(), observer.schema_version()), (data, schema), "no commit ({column})");
    }
}

#[test]
fn push1_bad_packed_refuses_before_legacy_mutation() {
    // A packed hlc that is not an INTEGER is refused before any legacy step. The table still lacks its split and
    // reason columns, both packed-column indexes are present, and the ledger holds the INTEGER sentinel. Each
    // storage class gets its own estate.
    let cases = [
        (Value::Null, "NULL"),
        (Value::Text("abc".into()), "'abc'"),
        (Value::Real(0.5), "0.5"),
        (Value::Blob(vec![0x01]), "X'01'"),
    ];
    for (i, (hlc, quoted)) in cases.into_iter().enumerate() {
        let db = TempDb::new(&format!("pre_push1_bad_{i}"));
        let sentinel = pre_push1_estate(&db.0, true);
        let refused = insert_legacy(&raw(&db.0), hlc.clone()).0;
        let storage = storage_at(&db.0);
        let observer = Observer::open(&db.0);
        let (data, schema) = (observer.data_version(), observer.schema_version());
        let columns = observer.audit_columns();
        let (indexes, ledger) = {
            let conn = raw(&db.0);
            (audit_index_names(&conn), applied_at(&conn))
        };
        #[cfg(feature = "test-support")]
        let changes = storage.repair_connection_total_changes();
        let err = storage.repair_audit_chronology(REPAIR_NOW_MS).expect_err("a non-INTEGER packed hlc is refused");
        assert!(
            matches!(&err, StorageError::CorruptStoredValue { table, column, stored_text }
                if table == "_storagekit_audit" && column == "hlc" && stored_text == quoted),
            "exact refusal for {quoted}: {err:?}"
        );
        #[cfg(feature = "test-support")]
        assert_eq!(storage.repair_connection_total_changes(), changes, "the repair connection changes no row");

        let conn = raw(&db.0);
        assert_eq!(packed_value(&conn, refused), hlc, "the refused row is unchanged ({quoted})");
        assert_eq!(
            packed_value(&conn, sentinel.event),
            Value::Integer(packed(at(1_000_000_000, 0, 1))),
            "the sentinel row is not written ({quoted})"
        );
        assert_eq!(audit_index_names(&conn), indexes, "no packed-column index is dropped ({quoted})");
        assert_eq!(applied_at(&conn), ledger, "the ledger keeps its INTEGER sentinel ({quoted})");
        assert_eq!(observer.audit_columns(), columns, "no split or reason column is added ({quoted})");
        assert_eq!(observer.audit_rows(), 2, "no row is added or removed ({quoted})");
        assert_eq!((observer.data_version(), observer.schema_version()), (data, schema), "no commit ({quoted})");
    }
}

#[test]
fn push1_reason_and_packed_indexes_are_idempotent() {
    // Each legacy step on its own: the reason column missing, or one packed-column index present. The rows are
    // complete and the chronological indexes are healthy, so the report names no row and no index. The first
    // repair applies the step and the second changes nothing.
    let cases: [(&str, bool, Option<(&str, &str)>); 3] = [
        ("no_reason", true, None),
        ("hlc_index", false, Some((HLC_INDEX, HLC_DDL))),
        ("row_hlc_index", false, Some((ROW_HLC_INDEX, ROW_HLC_DDL))),
    ];
    for (tag, drop_reason, packed_index) in cases {
        let db = TempDb::new(tag);
        let conn = raw(&db.0);
        let ddl = if drop_reason { legacy_without_reason() } else { LEGACY_TABLE.to_owned() };
        conn.execute_batch(&ddl).expect("legacy audit table");
        add_components(&conn, false);
        conn.execute_batch(CHRONO_DDL).expect("chrono index");
        conn.execute_batch(ROW_CHRONO_DDL).expect("row chrono index");
        if let Some((_, index_ddl)) = packed_index {
            conn.execute_batch(index_ddl).expect("packed-column index");
        }
        let seeded: Vec<Seeded> = [at(1_000_000_000, 3, 2), at(0, 4, 0), at(1_790_000_000_000, 7, 1)]
            .into_iter()
            .map(|h| {
                let (event, row) = insert_stored(&conn, Stored::of(h));
                Seeded { event, row, hlc: h }
            })
            .collect();
        drop(conn);

        let storage = storage_at(&db.0);
        assert_eq!(
            storage.repair_audit_chronology(REPAIR_NOW_MS).expect("the first repair"),
            AuditChronologyRepairReport { rows_repaired: 0, rebuilt_indexes: Vec::new() },
            "the legacy step names no row and no index ({tag})"
        );
        let observer = Observer::open(&db.0);
        let conn = raw(&db.0);
        if drop_reason {
            assert!(observer.audit_columns().iter().any(|c| c == "reason"), "the reason column is added ({tag})");
        }
        if let Some((name, _)) = packed_index {
            assert!(!audit_index_names(&conn).iter().any(|n| n == name), "{name} is dropped");
        }
        assert_chronology_healthy(&db.0);
        assert_reads_back(&storage, &seeded);
        drop(conn);
        assert_repeat_writes_nothing(&storage, &db.0, &seeded);
    }
}
