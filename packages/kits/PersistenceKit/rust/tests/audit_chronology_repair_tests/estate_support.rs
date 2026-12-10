//! Seeded estates and the shipped-read checks: cursor pages, read-back, healthy chronology.

use persistence_kit::audit_log::AuditEvent;
use persistence_kit::sqlite::SqliteStorage;
use persistence_kit::Storage;
use substrate_types::hlc::HLC;
use uuid::Uuid;
use crate::historical_fixtures;

use super::probe_support::{covering, integrity, literal_entries, mismatches};
use super::row_support::{at, event_at};
use super::support::{INDEXES, audit_schema, copy_historical_fixture, raw, storage_at};

/// Pages of two through the shipped cursor read, chained by HLC, must equal the seeded events in HLC
/// order. A cursor is an HLC, so this needs distinct HLCs: two events that share one cannot be split
/// across pages.
pub(super) fn assert_cursor_pages(storage: &SqliteStorage, seeded: &[Seeded]) {
    let expected = chronological(seeded);
    assert!(expected.windows(2).all(|w| w[0].1 != w[1].1), "cursor pages need distinct HLCs");
    let audit = storage.audit_log();
    let page1 = audit.iterate(None, None, 2).expect("page 1");
    let page2 = audit.iterate(Some(page1.last().unwrap().hlc), None, 2).expect("page 2");
    let page3 = audit.iterate(Some(page2.last().unwrap().hlc), None, 2).expect("page 3");
    let paged: Vec<(Uuid, HLC)> = page1.iter().chain(&page2).chain(&page3).map(|e| (e.event_id, e.hlc)).collect();
    assert_eq!(paged, expected, "cursor pages chain with no gap or repeat");
}

/// A row a test expects to find, with the HLC a correct repair reads back for it.
pub(super) struct Seeded {
    pub(super) event: Uuid,
    pub(super) row: Uuid,
    pub(super) hlc: HLC,
}

/// The expected `(event, hlc)` pairs in chronological order, the order the shipped reads return.
fn chronological(seeded: &[Seeded]) -> Vec<(Uuid, HLC)> {
    let mut expected: Vec<(Uuid, HLC)> = seeded.iter().map(|s| (s.event, s.hlc)).collect();
    expected.sort_by_key(|(_, h)| (h.physical_time, h.logical_count, h.node_id));
    expected
}

/// Checks through the shipped reads that the estate holds exactly `seeded`: a global read in HLC order
/// that returns every seeded event, and each row's own events. Events that share an HLC may come back
/// in any order, because the global read orders by HLC alone.
pub(super) fn assert_reads_back(storage: &SqliteStorage, seeded: &[Seeded]) {
    let audit = storage.audit_log();
    let read: Vec<(Uuid, HLC)> = audit
        .iterate(None, None, 1000)
        .expect("global read")
        .iter()
        .map(|e| (e.event_id, e.hlc))
        .collect();
    let hlcs: Vec<HLC> = read.iter().map(|(_, h)| *h).collect();
    assert!(hlcs.windows(2).all(|w| w[0] <= w[1]), "global read in HLC order: {hlcs:?}");
    let mut got = read;
    got.sort_by_key(|(event, _)| *event);
    let mut want: Vec<(Uuid, HLC)> = seeded.iter().map(|s| (s.event, s.hlc)).collect();
    want.sort_by_key(|(event, _)| *event);
    assert_eq!(got, want, "global read returns exactly the seeded events");

    for s in seeded {
        let events = audit.events_for_row(s.row).expect("row read");
        assert_eq!(events.iter().map(|e| e.hlc).collect::<Vec<_>>(), vec![s.hlc], "events for row {}", s.row);
    }
}

/// Both chronological indexes are covering, hold no literal entries, and match the table exactly, and the
/// file passes `integrity_check`.
pub(super) fn assert_chronology_healthy(path: &str) {
    let conn = raw(path);
    assert_eq!(integrity(&conn), "ok", "integrity_check after the repair");
    for (index, columns) in INDEXES {
        assert!(covering(&conn, index, columns), "{index} must be a covering projection");
        assert_eq!(literal_entries(&conn, index), 0, "{index} holds no literal entries");
        assert_eq!(mismatches(&conn, index, columns), 0, "{index} must match the table");
    }
}

/// The historical estate. Three legacy rows carry a nonzero packed hlc and zero components, which is the
/// state a partial backfill leaves when the stale index hides them. Both chronological indexes are built
/// while the component names resolve as literals. The components are then added with the indexes kept.
/// Three intact rows follow: a modern full-width tuple, a physical-zero tuple with full-width logical and
/// node fields, and a complete packed-zero tuple.
pub(super) fn historical_estate(path: &str) -> Vec<Seeded> {
    drop(copy_historical_fixture(path, "HIST_RUST"));
    fixture_seeded("HIST_RUST", &[
        at(1_000_000_000, 0, 1), at(1_000_000_001, 2, -1), at(0, 4, 0),
        at(1_790_000_000_000, 7, 1), at(0, 65_535, 127), at(0, 0, 0),
    ])
}

/// Expected tuples remain test vectors, independent of decoding the stored fixture's component values.
/// Fixed IDs address the corresponding roles in the shared SQL without changing row order.
pub(super) fn fixture_seeded(variant: &str, hlcs: &[HLC]) -> Vec<Seeded> {
    let number = historical_fixtures::variant_number(variant);
    hlcs.iter().enumerate().map(|(index, &hlc)| {
        let role = u32::try_from(index + 1).expect("fixture role fits u32");
        Seeded {
            event: historical_fixtures::event_id(number, role),
            row: historical_fixtures::row_id(number, role),
            hlc,
        }
    }).collect()
}

/// A healthy estate, built through the ordinary open and append paths.
pub(super) fn healthy_estate(path: &str) -> Vec<Seeded> {
    let storage = storage_at(path);
    storage.open(&audit_schema()).expect("ordinary open of a fresh estate");
    let events: Vec<AuditEvent> = [at(1_790_000_000_000, 7, 1), at(0, 9, 3), at(0, 0, 0)]
        .into_iter()
        .map(event_at)
        .collect();
    let seeded = events.iter().map(|e| Seeded { event: e.event_id, row: e.row_id, hlc: e.hlc }).collect();
    storage.audit_log().append_batch(events).expect("append the healthy events");
    seeded
}
