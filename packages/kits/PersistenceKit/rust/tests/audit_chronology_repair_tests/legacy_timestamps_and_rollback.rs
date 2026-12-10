//! Legacy ledger timestamps, absent ledgers, rollback of every legacy step, repeat repairs, epoch `now`.

use persistence_kit::storage::IsolationLevel;
use persistence_kit::{AuditChronologyRepairReport, Storage, StorageError};
use rusqlite::types::Value;
use rusqlite::params;

use super::epoch_support::assert_epoch_now_refused;
use super::estate_support::healthy_estate;
use super::legacy_estate_support::{
    assert_no_notice, assert_repeat_writes_nothing, pre_push1_estate, repair_receivers,
};
use super::legacy_support::{
    BLOB_DDL, EPOCH_TEXT, OUTER_KEY, applied_at, audit_index_names, create_legacy_ledger,
    file_bytes, insert_ledger, packed_value, table_exists,
};
use super::observer_support::Observer;
use super::row_support::{Stored, at, insert_stored};
use super::support::{
    CHRONO_DDL, LEGACY_TABLE, REPAIR_NOW_MS, ROW_CHRONO_DDL, TempDb, add_components, raw,
    storage_at,
};

#[test]
fn push1_timestamps_reach_fixed_point() {
    // The ledger's applied_at in its legacy shapes. INTEGER 0 and the epoch TEXT are one sentinel, and the first
    // repair stamps both with the supplied `now`, formatted exactly. Other epoch-millisecond integers normalize
    // exactly, a non-sentinel TEXT is untouched, and a second repair with a different `now` writes nothing.
    // Each case is its own estate: a positive supplied instant and a negative one.
    for (tag, now_ms, stamp) in [
        ("timestamps_positive", 1_700_000_000_123_i64, "2023-11-14T22:13:20.123Z"),
        ("timestamps_negative", -1_i64, "1969-12-31T23:59:59.999Z"),
    ] {
        let db = TempDb::new(tag);
        let conn = raw(&db.0);
        conn.execute_batch(LEGACY_TABLE).expect("legacy audit table");
        add_components(&conn, false);
        conn.execute_batch(CHRONO_DDL).expect("chrono index");
        conn.execute_batch(ROW_CHRONO_DDL).expect("row chrono index");
        insert_stored(&conn, Stored::of(at(1_000_000_000, 3, 2)));
        create_legacy_ledger(&conn);
        insert_ledger(&conn, "kit_zero", Value::Integer(0));
        insert_ledger(&conn, "kit_epoch_text", Value::Text(EPOCH_TEXT.into()));
        insert_ledger(&conn, "kit_positive", Value::Integer(1_700_000_000_123));
        insert_ledger(&conn, "kit_minus_one", Value::Integer(-1));
        insert_ledger(&conn, "kit_minus_1001", Value::Integer(-1001));
        insert_ledger(&conn, "kit_iso", Value::Text("2026-01-01T00:00:00.000Z".into()));
        drop(conn);

        let storage = storage_at(&db.0);
        let first = storage.repair_audit_chronology(now_ms).expect("the first repair");
        assert_eq!(
            first,
            AuditChronologyRepairReport { rows_repaired: 0, rebuilt_indexes: Vec::new() },
            "the timestamp step is not a row or index repair ({tag})"
        );
        let ledger = applied_at(&raw(&db.0));
        let value = |kit: &str| -> Value {
            ledger.iter().find(|(k, _)| k == kit).map(|(_, v)| v.clone()).expect("a ledger row")
        };
        assert_eq!(
            value("kit_zero"),
            Value::Text(stamp.into()),
            "the INTEGER 0 sentinel takes the supplied instant exactly ({tag})"
        );
        assert_eq!(
            value("kit_epoch_text"),
            Value::Text(stamp.into()),
            "the epoch TEXT takes the same supplied instant exactly ({tag})"
        );
        assert_eq!(
            value("kit_positive"),
            Value::Text("2023-11-14T22:13:20.123Z".into()),
            "a positive epoch-millisecond value normalizes exactly"
        );
        assert_eq!(
            value("kit_minus_one"),
            Value::Text("1969-12-31T23:59:59.999Z".into()),
            "-1 ms normalizes exactly"
        );
        assert_eq!(
            value("kit_minus_1001"),
            Value::Text("1969-12-31T23:59:58.999Z".into()),
            "-1001 ms normalizes exactly"
        );
        assert_eq!(value("kit_iso"), Value::Text("2026-01-01T00:00:00.000Z".into()), "a non-sentinel TEXT is untouched");

        let observer = Observer::open(&db.0);
        let (data, schema) = (observer.data_version(), observer.schema_version());
        #[cfg(feature = "test-support")]
        let changes = storage.repair_connection_total_changes();
        let files = file_bytes(&db.0);
        assert_eq!(
            storage.repair_audit_chronology(1_700_000_001_124).expect("the second repair"),
            AuditChronologyRepairReport { rows_repaired: 0, rebuilt_indexes: Vec::new() }
        );
        #[cfg(feature = "test-support")]
        assert_eq!(storage.repair_connection_total_changes(), changes, "the second repair updates no ledger row ({tag})");
        assert_eq!(
            (observer.data_version(), observer.schema_version()),
            (data, schema),
            "the second repair commits nothing ({tag})"
        );
        assert_eq!(file_bytes(&db.0), files, "the second repair writes no file byte ({tag})");
        assert_eq!(applied_at(&raw(&db.0)), ledger, "the second repair leaves every timestamp as it was ({tag})");
    }
}

#[test]
fn push1_absent_ledger_stays_absent() {
    // With no migration ledger the legacy steps still run, and the repair creates no ledger, on either call.
    let db = TempDb::new("absent_ledger");
    pre_push1_estate(&db.0, false);
    let storage = storage_at(&db.0);
    assert_eq!(
        storage.repair_audit_chronology(REPAIR_NOW_MS).expect("the first repair").rows_repaired,
        1,
        "the packed-only row is recovered"
    );
    assert!(!table_exists(&raw(&db.0), "_storagekit_migrations"), "the repair creates no ledger");
    storage.repair_audit_chronology(REPAIR_NOW_MS).expect("the second repair");
    assert!(!table_exists(&raw(&db.0), "_storagekit_migrations"), "a repeated repair creates no ledger");
}

#[test]
fn push1_failure_rolls_back_all_legacy_steps() {
    // A forced abort on the audit UPDATE (the last write) or the earlier ledger UPDATE rolls back every
    // completed step. The split and reason columns, packed-column indexes, audit rows and ledger must match
    // their pre-repair state. The error is the BackendError the abort raised.
    for (tag, table, message) in [
        ("abort_audit", "_storagekit_audit", "pk-push1 forced audit abort"),
        ("abort_ledger", "_storagekit_migrations", "pk-push1 forced ledger abort"),
    ] {
        let db = TempDb::new(tag);
        let sentinel = pre_push1_estate(&db.0, true);
        raw(&db.0)
            .execute_batch(&format!(
                r#"CREATE TRIGGER "pk_push1_forced_abort" BEFORE UPDATE ON "{table}" BEGIN SELECT RAISE(ABORT, '{message}'); END"#
            ))
            .expect("install the abort trigger");
        let storage = storage_at(&db.0);
        let observer = Observer::open(&db.0);
        let columns = observer.audit_columns();
        let (indexes, ledger, hlc) = {
            let conn = raw(&db.0);
            (audit_index_names(&conn), applied_at(&conn), packed_value(&conn, sentinel.event))
        };
        let versions = (observer.data_version(), observer.schema_version());
        let err = storage.repair_audit_chronology(REPAIR_NOW_MS).expect_err("the forced abort fails the repair");
        assert!(
            matches!(&err, StorageError::BackendError { underlying } if underlying.contains(message)),
            "the abort surfaces as BackendError ({tag}): {err:?}"
        );
        assert_eq!(observer.audit_columns(), columns, "the split and reason columns roll back ({tag})");
        let conn = raw(&db.0);
        assert_eq!(audit_index_names(&conn), indexes, "the packed-column index drops roll back ({tag})");
        assert_eq!(applied_at(&conn), ledger, "the ledger timestamp rolls back ({tag})");
        assert_eq!(packed_value(&conn, sentinel.event), hlc, "the sentinel row is unchanged ({tag})");
        assert_eq!(observer.audit_rows(), 1, "no row is added or removed ({tag})");
        assert_eq!((observer.data_version(), observer.schema_version()), versions, "no repair commit ({tag})");
    }
}

#[test]
fn push1_outer_rollback_restores_all_legacy_steps() {
    // The caller writes first, through its transaction's blob store, then runs the repair inside the same
    // transaction. The repair releases its savepoint without committing the caller's transaction: an independent
    // reader still sees the pre-repair schema and no commit while the block is open. On caller rollback, its write and every
    // legacy step roll back with it. The write is a blob, because the transaction seam reaches no ledger row
    // without `migrate`, which would run the legacy steps itself.
    let db = TempDb::new("outer");
    let sentinel = pre_push1_estate(&db.0, true);
    raw(&db.0).execute_batch(BLOB_DDL).expect("the blob table the caller writes to");
    let storage = storage_at(&db.0);
    let observer = Observer::open(&db.0);
    let columns = observer.audit_columns();
    let versions = (observer.data_version(), observer.schema_version());
    let (indexes, ledger, hlc) = {
        let conn = raw(&db.0);
        (audit_index_names(&conn), applied_at(&conn), packed_value(&conn, sentinel.event))
    };

    let mut inside: Option<(Result<AuditChronologyRepairReport, StorageError>, Vec<String>, (i64, i64))> = None;
    let outcome = storage.transaction(IsolationLevel::Serializable, &mut |txn| {
        txn.blob_store().put(OUTER_KEY, b"outer")?;
        let report = storage.repair_audit_chronology(REPAIR_NOW_MS);
        inside = Some((report, observer.audit_columns(), (observer.data_version(), observer.schema_version())));
        Err(StorageError::BackendError { underlying: "pk-push1 caller rollback".into() })
    });
    assert!(outcome.is_err(), "the caller's block failed, so its transaction rolled back");
    let (report, seen, seen_versions) = inside.expect("the caller's block ran");
    assert!(
        matches!(&report, Ok(r) if r.rows_repaired == 1),
        "the repair inside the caller's transaction finds the packed-only row: {report:?}"
    );
    assert_eq!(seen, columns, "the repair commits nothing while the caller's transaction is open");
    assert_eq!(seen_versions, versions, "the observer sees no commit while the caller's transaction is open");

    let conn = raw(&db.0);
    let outer: i64 = conn
        .query_row(r#"SELECT COUNT(*) FROM "_storagekit_blobs" WHERE "key" = ?1"#, params![OUTER_KEY], |r| r.get(0))
        .expect("count the caller's write");
    assert_eq!(outer, 0, "the caller's write is absent after the rollback");
    assert_eq!(observer.audit_columns(), columns, "the split and reason columns roll back with the caller");
    assert_eq!(audit_index_names(&conn), indexes, "the packed-column index drops roll back with the caller");
    assert_eq!(applied_at(&conn), ledger, "the ledger timestamp rolls back with the caller");
    assert_eq!(packed_value(&conn, sentinel.event), hlc, "the packed-only row is unchanged");
    assert_eq!(
        (observer.data_version(), observer.schema_version()),
        versions,
        "the caller's rollback leaves no commit"
    );
}

#[test]
fn push1_repeat_and_healthy_write_nothing() {
    // A healthy estate from the ordinary open path has nothing to repair, so two repairs write nothing. A legacy
    // estate is repaired once, and two repairs after that write nothing. Receivers on the repair's tables stay
    // empty throughout, healthy and legacy: the repair emits no observer notification.
    let healthy = TempDb::new("push1_healthy");
    let seeded = healthy_estate(&healthy.0);
    let storage = storage_at(&healthy.0);
    let notices = repair_receivers(&storage);
    assert_repeat_writes_nothing(&storage, &healthy.0, &seeded);
    assert_no_notice(&notices);

    let legacy = TempDb::new("push1_legacy");
    let sentinel = pre_push1_estate(&legacy.0, true);
    let storage = storage_at(&legacy.0);
    let notices = repair_receivers(&storage);
    let first = storage.repair_audit_chronology(REPAIR_NOW_MS);
    assert!(
        matches!(&first, Ok(r) if r.rows_repaired == 1),
        "the first repair applies the legacy steps and recovers the packed-only row: {first:?}"
    );
    assert_no_notice(&notices);
    assert_repeat_writes_nothing(&storage, &legacy.0, std::slice::from_ref(&sentinel));
    assert_no_notice(&notices);
}

#[test]
fn now_canonical_epoch_refuses_before_mutation() {
    // A `now` that formats to the epoch is the S-271 sentinel. It is refused before any mutation, on a legacy estate
    // that needs every legacy step (split and reason columns, packed indexes, ledger) and on a healthy estate. A
    // stamp written at the epoch would make a second repair with a different `now` update the sentinel.
    let damaged = TempDb::new("epoch_damaged");
    pre_push1_estate(&damaged.0, true);
    assert_epoch_now_refused(&damaged.0, "damaged");
    let healthy = TempDb::new("epoch_healthy");
    healthy_estate(&healthy.0);
    assert_epoch_now_refused(&healthy.0, "healthy");
}
