// ObserverSinkConformanceTests.swift
//
// Conformance tests for the ObserverSink module. They cover the emit →
// IntellectusLib → PersistenceKit store → readback pipeline and the
// retention roll-off path. Sections are grouped under the MARK headers below.

import Testing
import Foundation
import IntellectusLib
import PersistenceKit
import PersistenceKitSQLite
// SQLCipher: the migration and clamp tests seed databases through the C API. Must be
// the same vendored engine as PersistenceKitSQLite, not system SQLite3
// (see Package.swift).
import SQLCipher
@testable import ObserverSink

// MARK: - Test helpers

/// Serializes access to the Intellectus process-wide installed sink and enabled
/// flag among `metricEmitReadback`, `eventEmitReadback`, and
/// `sinkDiscardsWhenMonitoringOff` across their install → report → query span.
/// Only tests that acquire this lock are serialized. Their Rust twins hold
/// `INTELLECTUS_TEST_LOCK` for the same reason. Each test defers disabling after
/// deferring release, so disabling runs first on every exit, including a throwing
/// `#require`.
private final class IntellectusTestLock: @unchecked Sendable {
    static let shared = IntellectusTestLock()

    private let lock = NSLock()
    private var held = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if held {
                waiters.append(continuation)
                lock.unlock()
                return
            }
            held = true
            lock.unlock()
            continuation.resume()
        }
    }

    func release() {
        let next: CheckedContinuation<Void, Never>?
        lock.lock()
        if waiters.isEmpty {
            held = false
            next = nil
        } else {
            next = waiters.removeFirst()
        }
        lock.unlock()
        next?.resume()
    }
}

/// Create a fresh temporary SQLite URL for each test.
private func makeTempURL() -> URL {
    let tmp = FileManager.default.temporaryDirectory
        .appendingPathComponent("observer-sink-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    return tmp.appendingPathComponent("stats.sqlite")
}

/// Open a fresh StatsStore at a temporary URL.
private func makeStore() async throws -> StatsStore {
    let store = try StatsStore(url: makeTempURL())
    try await store.open()
    return store
}

/// A raw test connection that SQLite did not open. Thrown by `openGatedRawConnection`.
struct RawConnectionOpenError: Error, CustomStringConvertible {
    let path: String
    let code: Int32

    var description: String {
        "could not open raw SQLite connection at \(path): rc=\(code)"
    }
}

/// Open a raw SQLite connection with READWRITE | CREATE flags, through the
/// EstateEncryption initialisation gate that PersistenceKitSQLite's `SQLiteOpen`
/// wraps. If SQLite's recorded initialisation failed, the gate's refusal is
/// thrown unchanged, so the test fails instead of the refusal being masked
/// as an ordinary open failure (R-261, ESTATEENCRYPTION_SPEC §12.2). Every
/// caller closes the returned handle.
func openGatedRawConnection(_ path: String) throws -> OpaquePointer {
    var db: OpaquePointer?
    let rc = try SQLiteOpen.sqliteOpenV2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
    guard rc == SQLITE_OK, let handle = db else {
        // SQLite can return a handle even on failure; close it before throwing.
        sqlite3_close(db)
        throw RawConnectionOpenError(path: path, code: rc)
    }
    return handle
}

/// The indices on `metric_samples` at schema v6, excluding the implicit
/// `sqlite_autoindex_*` indices that back the PRIMARY KEY on `row_id`.
private let v6MetricSampleIndexNames: Set<String> = [
    "idx_metric_samples_ts",
    "idx_metric_samples_dropbox_name_ts",
    "idx_metric_samples_name_ts",
]

// MARK: - Suite

struct ObserverSinkConformanceTests {

    // MARK: Schema / open

    @Test("StatsStore opens and reports correct schema version")
    func schemaVersion() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }
        // Pinned so that a schema bump is a deliberate test change.
        #expect(StatsStore.schemaVersion == 6)
    }

    @Test("Monitoring defaults ON for a new store")
    func monitoringDefaultsOnForNewStore() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Monitoring defaults to ON for new estates.
        let monitoringOn = try await store.isMonitoringEnabled()
        #expect(monitoringOn == true)
    }

    // MARK: Monitoring flag round-trip

    @Test("Monitoring flag write-read round-trip (default ON)")
    func monitoringFlagRoundTrip() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Default is ON.
        #expect(try await store.isMonitoringEnabled() == true)

        // Disable.
        try await store.setMonitoringEnabled(false)
        #expect(try await store.isMonitoringEnabled() == false)

        // Re-enable.
        try await store.setMonitoringEnabled(true)
        #expect(try await store.isMonitoringEnabled() == true)
    }

    @Test("Operator-set monitoring off survives store reopen")
    func operatorMonitoringOffSurvivesReopen() async throws {
        let url = makeTempURL()

        // Fresh open: monitoring=1, source=default.
        let store1 = try StatsStore(url: url)
        try await store1.open()
        #expect(try await store1.isMonitoringEnabled() == true)
        // User explicitly turns monitoring off.
        try await store1.setMonitoringEnabled(false)
        #expect(try await store1.isMonitoringEnabled() == false)
        await store1.close()

        // Re-open: monitoring "0" with source "user" matches no migration arm, so open()
        // must NOT flip it back to 1.
        let store2 = try StatsStore(url: url)
        try await store2.open()
        defer { Task { await store2.close() } }
        // Source was "user" → migration skips → monitoring stays off.
        #expect(try await store2.isMonitoringEnabled() == false,
                "Operator-set monitoring off must survive a store re-open")
    }

    @Test("setMonitoringEnabled records monitoring_source user")
    func setMonitoringEnabledRecordsUserSource() async throws {
        let url = makeTempURL()
        let store = try StatsStore(url: url)
        try await store.open()
        defer { Task { await store.close() } }

        #expect(try readMonitoringSource(at: url) == "default")

        try await store.setMonitoringEnabled(false)
        #expect(try await store.isMonitoringEnabled() == false)
        #expect(try readMonitoringSource(at: url) == "user")

        let secondURL = makeTempURL()
        let secondStore = try StatsStore(url: secondURL)
        try await secondStore.open()
        defer { Task { await secondStore.close() } }

        #expect(try readMonitoringSource(at: secondURL) == "default")

        try await secondStore.setMonitoringEnabled(true)
        #expect(try await secondStore.isMonitoringEnabled() == true)
        #expect(try readMonitoringSource(at: secondURL) == "user")
    }

    // MARK: Metric emit path

    @Test("Emit .metric → stored → readback matches")
    func metricEmitReadback() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }
        try await store.setMonitoringEnabled(true)

        let dropboxID = "test-dropbox-metric"
        let sink = PersistenceStatsSink(store: store, dropboxID: dropboxID)
        await IntellectusTestLock.shared.acquire()
        defer { IntellectusTestLock.shared.release() }
        Intellectus.install(sink: sink)
        Intellectus.setEnabled(true)
        defer { Intellectus.setEnabled(false) }

        let ts: Double = 1_700_000_000.0
        let tags: [String: String] = ["kit": "TestKit", "op": "capture"]
        Intellectus.report(.metric(
            name: "locus.capture.latency_ms",
            value: 42.0,
            tags: tags,
            ts: ts
        ))

        // PersistenceStatsSink persists via an unstructured task; poll with a
        // deadline rather than one fixed sleep, because a loaded machine (the
        // full test lane) can hold the task past any single interval.
        var rows = try await store.queryMetrics(dropboxID: dropboxID)
        for _ in 0..<50 where rows.isEmpty {   // up to ~5 s
            try await Task.sleep(nanoseconds: 100_000_000)
            rows = try await store.queryMetrics(dropboxID: dropboxID)
        }
        #expect(rows.count == 1, "Expected exactly one metric row")

        let row = try #require(rows.first)
        #expect(row.name == "locus.capture.latency_ms")
        #expect(row.value == 42.0)
        #expect(row.tags["kit"] == "TestKit")
        #expect(row.tags["op"] == "capture")
        #expect(row.dropboxID == dropboxID)
        // ts stored as ISO-8601 TEXT and read back as Date; check epoch matches within 1 s
        // (millisecond-precision encoding may introduce sub-millisecond rounding).
        #expect(abs(row.ts.timeIntervalSince1970 - ts) < 1.0)
    }

    // MARK: Event emit path

    @Test("Emit .event → stored → readback matches")
    func eventEmitReadback() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }
        try await store.setMonitoringEnabled(true)

        let dropboxID = "test-dropbox-event"
        let sink = PersistenceStatsSink(store: store, dropboxID: dropboxID)
        await IntellectusTestLock.shared.acquire()
        defer { IntellectusTestLock.shared.release() }
        Intellectus.install(sink: sink)
        Intellectus.setEnabled(true)
        defer { Intellectus.setEnabled(false) }

        let ts: Double = 1_700_000_001.0
        let rowUUID = UUID().uuidString
        let estateID = "estate-abc-123"
        Intellectus.report(.event(
            kind: .think,
            nounType: 7,
            rowID: rowUUID,
            estate: estateID,
            ts: ts
        ))

        // Deadline poll — same rationale as the metric readback above.
        var rows = try await store.queryEvents(dropboxID: dropboxID)
        for _ in 0..<50 where rows.isEmpty {   // up to ~5 s
            try await Task.sleep(nanoseconds: 100_000_000)
            rows = try await store.queryEvents(dropboxID: dropboxID)
        }
        #expect(rows.count == 1, "Expected exactly one event row")

        let row = try #require(rows.first)
        #expect(row.kind == "think")
        #expect(row.nounType == 7)
        #expect(row.rowIDStr == rowUUID)
        #expect(row.estate == estateID)
        #expect(row.dropboxID == dropboxID)
        #expect(abs(row.ts.timeIntervalSince1970 - ts) < 1.0)
    }

    // MARK: Monitoring off — no writes

    @Test("Sink discards samples when store monitoring flag is off")
    func sinkDiscardsWhenMonitoringOff() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Monitoring defaults ON; turn it off explicitly to exercise the discard path.
        try await store.setMonitoringEnabled(false)
        let dropboxID = "test-dropbox-off"
        let sink = PersistenceStatsSink(store: store, dropboxID: dropboxID)
        await IntellectusTestLock.shared.acquire()
        defer { IntellectusTestLock.shared.release() }
        Intellectus.install(sink: sink)
        Intellectus.setEnabled(true)
        defer { Intellectus.setEnabled(false) }

        Intellectus.report(.metric(
            name: "should.not.land",
            value: 99.0,
            tags: [:],
            ts: 1_000_000.0
        ))

        // Negative check, timing-based. The test proves that no metric row was
        // written within 100 ms of report(_:). It does not prove the sink's Task
        // finished: a Task slower than 100 ms would pass vacuously.
        try await Task.sleep(nanoseconds: 100_000_000)

        let rows = try await store.queryMetrics(dropboxID: dropboxID)
        #expect(rows.isEmpty, "Expected no rows when monitoring is off")
    }

    // MARK: Retention roll-off

    @Test("deleteMetricsBefore rolls off old rows, keeps new rows")
    func retentionMetrics() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Insert directly (bypassing the sink) to control ts precisely.
        let dropboxID = "test-dropbox-retention"

        // "old" rows: ts before cutoff (epoch 1000)
        let cutoff = Date(timeIntervalSince1970: 1000.0)
        let nowForTest = Date(timeIntervalSince1970: 2000.0)   // deterministic "now"

        try await store.insertMetric(name: "old.metric", value: 1.0, tags: [:], ts: 500.0,
                                      dropboxID: dropboxID)
        try await store.insertMetric(name: "old.metric", value: 2.0, tags: [:], ts: 999.0,
                                      dropboxID: dropboxID)

        // Two new rows (ts ≥ cutoff).
        try await store.insertMetric(name: "new.metric", value: 3.0, tags: [:], ts: 1000.0,
                                      dropboxID: dropboxID)
        try await store.insertMetric(name: "new.metric", value: 4.0, tags: [:], ts: 1500.0,
                                      dropboxID: dropboxID)

        let beforeCount = try await store.queryMetrics(dropboxID: dropboxID).count
        #expect(beforeCount == 4)

        // Apply retention: delete rows with ts < cutoff (strictly less than).
        let deleted = try await store.deleteMetricsBefore(cutoff: cutoff, now: nowForTest)
        #expect(deleted == 2, "Expected 2 old rows deleted")

        let afterRows = try await store.queryMetrics(dropboxID: dropboxID)
        #expect(afterRows.count == 2, "Expected 2 new rows kept")

        // Verify the surviving rows are the "new" ones (ts ≥ 1000).
        for row in afterRows {
            #expect(row.ts.timeIntervalSince1970 >= 1000.0 - 1.0,
                    "Survived row ts should be at or after cutoff (within 1 s rounding)")
            #expect(row.name == "new.metric")
        }
    }

    @Test("deleteEventsBefore rolls off old event rows, keeps new rows")
    func retentionEvents() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let dropboxID = "test-dropbox-retention-events"
        let cutoff = Date(timeIntervalSince1970: 1000.0)
        let nowForTest = Date(timeIntervalSince1970: 2000.0)

        try await store.insertEvent(kind: "capture", nounType: 1, rowID: UUID().uuidString,
                                     estate: "e1", ts: 500.0, dropboxID: dropboxID)
        try await store.insertEvent(kind: "think", nounType: 2, rowID: UUID().uuidString,
                                    estate: "e1", ts: 999.0, dropboxID: dropboxID)

        // Two new event rows (ts ≥ cutoff).
        try await store.insertEvent(kind: "capture", nounType: 3, rowID: UUID().uuidString,
                                     estate: "e1", ts: 1000.0, dropboxID: dropboxID)
        try await store.insertEvent(kind: "think", nounType: 4, rowID: UUID().uuidString,
                                    estate: "e1", ts: 1500.0, dropboxID: dropboxID)

        let deleted = try await store.deleteEventsBefore(cutoff: cutoff, now: nowForTest)
        #expect(deleted == 2)

        let afterRows = try await store.queryEvents(dropboxID: dropboxID)
        #expect(afterRows.count == 2)

        for row in afterRows {
            #expect(row.ts.timeIntervalSince1970 >= 1000.0 - 1.0)
        }
    }

    // The next two tests share one six-vector set, written to both tables.
    // Vectors 1-3 fall in the ceiling second and are removed. Vectors 1 and 2 are
    // out of range and clamp to the ceiling. Vector 3 is the ceiling second itself
    // and is in range. Vector 4 is one second below the ceiling and is kept. Vector 5
    // is old and removed. Vector 6 is new and kept. PersistenceKit writes any ts above
    // 9999-12-31T23:59:59.999Z as that ceiling (PERSISTENCEKIT_SPEC I-3), so a clamped
    // row can never fall below a real cutoff. Retention must therefore remove the
    // ceiling second as well.

    @Test("deleteMetricsBefore removes clamp-ceiling metric rows and the old row, keeps the row one second below the ceiling")
    func retentionRemovesCeilingMetrics() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let dropboxID = "test-dropbox-retention-ceiling-metrics"
        let cutoff = Date(timeIntervalSince1970: 2000.0)
        let nowForTest = Date(timeIntervalSince1970: 2000.0)   // deterministic "now"

        // 1. Milliseconds stamped as seconds: roughly the year 55,800, so it clamps to the ceiling.
        try await store.insertMetric(name: "ceiling.ms_as_seconds", value: 1.0, tags: [:],
                                      ts: 1_700_000_000_000.0, dropboxID: dropboxID)
        // 2. Fractional out-of-range value: also clamps to the same ceiling.
        try await store.insertMetric(name: "ceiling.fractional", value: 2.0, tags: [:],
                                      ts: 1_700_000_000_000.5, dropboxID: dropboxID)
        // 3. Exactly the ceiling second, 9999-12-31T23:59:59Z: in range, so it is not clamped,
        //    but it is inside the ceiling second and is removed.
        try await store.insertMetric(name: "ceiling.exact_second", value: 3.0, tags: [:],
                                      ts: 253_402_300_799.0, dropboxID: dropboxID)
        // 4. One second below the ceiling, 9999-12-31T23:59:58Z: outside the ceiling
        //    second, so it is kept. This row pins the ceiling at one second wide.
        try await store.insertMetric(name: "keep.below_ceiling", value: 4.0, tags: [:],
                                      ts: 253_402_300_798.0, dropboxID: dropboxID)
        // 5. Old row, before the cutoff: removed by the plain cutoff rule.
        try await store.insertMetric(name: "remove.old", value: 5.0, tags: [:],
                                      ts: 1000.0, dropboxID: dropboxID)
        // 6. New row, after the cutoff: kept.
        try await store.insertMetric(name: "keep.new", value: 6.0, tags: [:],
                                      ts: 3000.0, dropboxID: dropboxID)

        // Guard: all six rows are stored, so a later count can only drop through the delete.
        let beforeCount = try await store.queryMetrics(dropboxID: dropboxID).count
        #expect(beforeCount == 6, "Expected all six vectors stored before retention")

        let deleted = try await store.deleteMetricsBefore(cutoff: cutoff, now: nowForTest)
        #expect(deleted == 4, "Expected 4 deleted: three clamp-ceiling rows and the old row")

        // Survivors are identified by name and count. Stored ts text differs across ports.
        let afterRows = try await store.queryMetrics(dropboxID: dropboxID)
        #expect(afterRows.count == 2, "Expected 2 surviving rows")
        #expect(afterRows.map(\.name).sorted() == ["keep.below_ceiling", "keep.new"],
                "Expected only the row one second below the ceiling and the new row to survive")
    }

    @Test("deleteEventsBefore removes clamp-ceiling event rows and the old row, keeps the row one second below the ceiling")
    func retentionRemovesCeilingEvents() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let dropboxID = "test-dropbox-retention-ceiling-events"
        let cutoff = Date(timeIntervalSince1970: 2000.0)
        let nowForTest = Date(timeIntervalSince1970: 2000.0)   // deterministic "now"

        // Same six vectors as retentionRemovesCeilingMetrics. The estate row id carries
        // the vector label. The store keeps it as TEXT and does not validate it as a UUID.
        // kind stays a real EventKind value ("capture" or "think").
        // 1. Milliseconds stamped as seconds: clamps to the ceiling.
        try await store.insertEvent(kind: "capture", nounType: 1, rowID: "ceiling.ms_as_seconds",
                                     estate: "e1", ts: 1_700_000_000_000.0, dropboxID: dropboxID)
        // 2. Fractional out-of-range value: clamps to the same ceiling.
        try await store.insertEvent(kind: "think", nounType: 2, rowID: "ceiling.fractional",
                                     estate: "e1", ts: 1_700_000_000_000.5, dropboxID: dropboxID)
        // 3. Exactly the ceiling second: in range, removed.
        try await store.insertEvent(kind: "capture", nounType: 3, rowID: "ceiling.exact_second",
                                     estate: "e1", ts: 253_402_300_799.0, dropboxID: dropboxID)
        // 4. One second below the ceiling: outside the ceiling second, kept.
        try await store.insertEvent(kind: "think", nounType: 4, rowID: "keep.below_ceiling",
                                     estate: "e1", ts: 253_402_300_798.0, dropboxID: dropboxID)
        // 5. Old row, before the cutoff: removed by the plain cutoff rule.
        try await store.insertEvent(kind: "capture", nounType: 5, rowID: "remove.old",
                                     estate: "e1", ts: 1000.0, dropboxID: dropboxID)
        // 6. New row, after the cutoff: kept.
        try await store.insertEvent(kind: "think", nounType: 6, rowID: "keep.new",
                                     estate: "e1", ts: 3000.0, dropboxID: dropboxID)

        // Guard: all six rows are stored, so a later count can only drop through the delete.
        let beforeCount = try await store.queryEvents(dropboxID: dropboxID).count
        #expect(beforeCount == 6, "Expected all six vectors stored before retention")

        let deleted = try await store.deleteEventsBefore(cutoff: cutoff, now: nowForTest)
        #expect(deleted == 4, "Expected 4 deleted: three clamp-ceiling rows and the old row")

        // Survivors are identified by estate row label and count. Stored ts text differs across ports.
        let afterRows = try await store.queryEvents(dropboxID: dropboxID)
        #expect(afterRows.count == 2, "Expected 2 surviving rows")
        #expect(afterRows.map(\.rowIDStr).sorted() == ["keep.below_ceiling", "keep.new"],
                "Expected only the row one second below the ceiling and the new row to survive")
    }

    // MARK: Tags JSON round-trip

    @Test("Tag map encodes and decodes correctly through the store")
    func tagsJSONRoundTrip() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let dropboxID = "test-dropbox-tags"
        let tags = ["alpha": "one", "beta": "two", "gamma": "three"]
        try await store.insertMetric(name: "tags.test", value: 0.0, tags: tags,
                                      ts: 1_000_000.0, dropboxID: dropboxID)

        let rows = try await store.queryMetrics(dropboxID: dropboxID)
        let row = try #require(rows.first)
        #expect(row.tags["alpha"] == "one")
        #expect(row.tags["beta"] == "two")
        #expect(row.tags["gamma"] == "three")
        #expect(row.tags.count == 3)
    }

    // MARK: Empty tags

    @Test("Empty tag map is stored and decoded as empty dictionary")
    func emptyTagsRoundTrip() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let dropboxID = "test-dropbox-emptytags"
        try await store.insertMetric(name: "no.tags", value: 5.0, tags: [:],
                                      ts: 1_000_000.0, dropboxID: dropboxID)

        let rows = try await store.queryMetrics(dropboxID: dropboxID)
        let row = try #require(rows.first)
        #expect(row.tags.isEmpty)
    }

    // MARK: Monitoring flag survives re-open (persistent switch)

    @Test("Monitoring flag set to ON survives closing and re-opening the store")
    func monitoringFlagSurvivesReopen() async throws {
        // The manager's on/off switch must persist across process restarts.
        // open() seeds defaults only when absent, so a re-open must NOT reset
        // an operator-set "1" back to "0".
        let url = makeTempURL()

        let first = try StatsStore(url: url)
        try await first.open()
        try await first.setMonitoringEnabled(true)
        await first.close()

        let second = try StatsStore(url: url)
        try await second.open()
        defer { Task { await second.close() } }
        #expect(try await second.isMonitoringEnabled() == true,
                "monitoring flag must survive re-open")
    }

    // MARK: DB-layer health (StorageIntrospection)

    @Test("storageStats reports the SQLite-backed store's own DB-layer health")
    func storageStatsReportsBackendHealth() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Write a row so the store has some content (non-zero size).
        try await store.insertMetric(name: "health.probe", value: 1.0, tags: [:],
                                     ts: 1_000_000.0, dropboxID: "test-dropbox-health")

        // The SQLite backend conforms to StorageIntrospection, so this is non-nil.
        let nowForTest = Date(timeIntervalSince1970: 2_000_000.0)
        let stats = try #require(try await store.storageStats(now: nowForTest))

        // SQLite supplies size and page fields.
        #expect(stats.logicalSizeBytes > 0)
        #expect(stats.pageSize != nil)
        #expect(stats.pageCount != nil)
        // capturedAt is the caller-supplied deterministic clock.
        #expect(stats.capturedAt == nowForTest)
    }

    // MARK: queryMetricsByNames — name-IN filter

    @Test("queryMetricsByNames returns only rows matching the named set")
    func queryMetricsByNamesFiltersCorrectly() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let dropboxID = "test-dropbox-bynames"
        try await store.insertMetric(name: "a", value: 1.0, tags: [:], ts: 100.0, dropboxID: dropboxID)
        try await store.insertMetric(name: "b", value: 2.0, tags: [:], ts: 101.0, dropboxID: dropboxID)
        try await store.insertMetric(name: "c", value: 3.0, tags: [:], ts: 102.0, dropboxID: dropboxID)

        let rows = try await store.queryMetricsByNames(["a", "b"])
        #expect(rows.count == 2, "Expected exactly 2 rows (a and b)")
        let names = Set(rows.map(\.name))
        #expect(names == ["a", "b"], "Expected only names 'a' and 'b'")
        #expect(!names.contains("c"), "Row 'c' must not appear in the result")
    }

    @Test("queryMetricsByNames clamps an oversized limit to maxMetricRowsPerNamedQuery")
    func queryMetricsByNamesClampsOversizedLimit() async throws {
        let url = makeTempURL()
        let store = try StatsStore(url: url)
        try await store.open()
        defer { Task { await store.close() } }

        // Seed cap + 8 rows through a raw connection in one transaction so the
        // clamp is observable without the cost of a commit per row. The name,
        // value, tags, timestamp and dropbox match insertMetric for each i; tags
        // are "{}" and timestamps are ISO-8601 UTC TEXT with milliseconds.
        // The row_id is a deterministic uppercase UUID unique per i rather than
        // the random UUID insertMetric generates. Close the connection before querying.
        let cap = StatsStore.maxMetricRowsPerNamedQuery
        let total = cap + 8
        do {
            let db = try openGatedRawConnection(url.path)
            defer { sqlite3_close(db) }
            for sql in [
                "BEGIN",
                """
                INSERT INTO "metric_samples" ("row_id", "name", "value", "tags", "ts", "dropbox_id")
                WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i < \(total - 1))
                SELECT printf('00000000-0000-4000-8000-%012X', i), 'clamp-metric', CAST(i AS REAL),
                       '{}', strftime('%Y-%m-%dT%H:%M:%fZ', i, 'unixepoch'), 'clamp-box'
                FROM n
                """,
                "COMMIT",
            ] {
                var errmsg: UnsafeMutablePointer<CChar>?
                let rc = sqlite3_exec(db, sql, nil, nil, &errmsg)
                if rc != SQLITE_OK {
                    let msg = errmsg.map { String(cString: $0) } ?? "rc=\(rc)"
                    sqlite3_free(errmsg)
                    throw StatsStoreTestError.seedFailed("clamp metric seed failed: \(msg)")
                }
            }
        }

        // Store-level bound: an oversized limit is clamped even when a
        // caller's own edge check is bypassed.
        let rows = try await store.queryMetricsByNames(["clamp-metric"], limit: Int.max)
        #expect(rows.count == cap,
                "Oversized limit must be clamped to the cap; got \(rows.count)")
        // DESC ordering: the newest row (highest ts) comes first, so the cap
        // drops the OLDEST rows, not the newest.
        #expect(rows.first?.ts == Date(timeIntervalSince1970: Double(total - 1)),
                "Clamped result must keep the newest rows (DESC)")

        // A normal small limit is unaffected by the clamp.
        let ten = try await store.queryMetricsByNames(["clamp-metric"], limit: 10)
        #expect(ten.count == 10, "A limit below the cap must be honoured exactly")
        #expect(ten.first?.ts == Date(timeIntervalSince1970: Double(total - 1)))

        // A negative limit must not bypass the cap: SQLite treats `LIMIT -1`
        // as unbounded, so the store floors negatives to 0 rows.
        let negative = try await store.queryMetricsByNames(["clamp-metric"], limit: -1)
        #expect(negative.isEmpty,
                "A negative limit must clamp to zero rows, not unbounded; got \(negative.count)")
    }

    @Test("queryMetricsByNames with empty set returns []")
    func queryMetricsByNamesEmptySetReturnsEmpty() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let dropboxID = "test-dropbox-bynames-empty"
        try await store.insertMetric(name: "x", value: 1.0, tags: [:], ts: 100.0, dropboxID: dropboxID)

        let rows = try await store.queryMetricsByNames([])
        #expect(rows.isEmpty, "Empty name set must return []")
    }

    @Test("queryMetricsByNames with dropboxID further filters by dropbox")
    func queryMetricsByNamesWithDropboxFilter() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        try await store.insertMetric(name: "m", value: 1.0, tags: [:], ts: 100.0, dropboxID: "box-1")
        try await store.insertMetric(name: "m", value: 2.0, tags: [:], ts: 101.0, dropboxID: "box-2")

        let rows = try await store.queryMetricsByNames(["m"], dropboxID: "box-1")
        #expect(rows.count == 1, "Expected 1 row for box-1 only")
        #expect(rows.first?.dropboxID == "box-1")
    }

    // MARK: countMetrics — COUNT(*) aggregate

    @Test("countMetrics returns correct row count")
    func countMetricsReturnsCorrectCount() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Empty store: count is zero.
        #expect(try await store.countMetrics() == 0, "Empty store must report 0")

        let dropboxID = "test-dropbox-count"
        try await store.insertMetric(name: "m1", value: 1.0, tags: [:], ts: 100.0, dropboxID: dropboxID)
        try await store.insertMetric(name: "m2", value: 2.0, tags: [:], ts: 101.0, dropboxID: dropboxID)
        try await store.insertMetric(name: "m3", value: 3.0, tags: [:], ts: 102.0, dropboxID: dropboxID)

        #expect(try await store.countMetrics() == 3, "Expected count 3 after three inserts")
    }

    // MARK: Metric name index (schema v6)

    /// A store created fresh opens at v6 with the name-only index already in
    /// place. No migration step runs on a fresh estate.
    @Test("Fresh store opens at version 6 with the name-only metric index")
    func freshStoreHasNameIndexAtV6() async throws {
        let url = makeTempURL()
        let store = try StatsStore(url: url)
        try await store.open()
        await store.close()

        #expect(try readStoredSchemaVersion(at: url) == 6,
                "a fresh store must record version 6 in _storagekit_migrations")
        #expect(try readMetricSampleIndexNames(at: url) == v6MetricSampleIndexNames,
                "a fresh store must carry exactly the three v6 metric_samples indices")
    }

    /// EXPLAIN for a name-only metric query (`WHERE name IN (...) ORDER BY ts`)
    /// must mention idx_metric_samples_name_ts in its plan.
    @Test("Name-only metric query plans a seek on idx_metric_samples_name_ts")
    func nameOnlyMetricQueryUsesNameIndex() async throws {
        let url = makeTempURL()
        let store = try StatsStore(url: url)
        try await store.open()
        await store.close()

        let details = try queryPlanDetails(
            at: url,
            sql: "SELECT * FROM metric_samples WHERE name IN ('a','b') ORDER BY ts DESC LIMIT 10"
        )
        #expect(details.contains { $0.contains("idx_metric_samples_name_ts") },
                "name-only query plan must use idx_metric_samples_name_ts; plan was \(details)")
    }

    // MARK: Topology snapshot write and read

    @Test("writeTopologySnapshot stores payload and latestTopologySnapshot returns it")
    func topologySnapshotRoundTrip() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let estate = "estate-topology-001"
        let generatedAt = Date(timeIntervalSince1970: 1_700_000_000.0)
        let payload = Data("""
            {"nodes":[],"edges":[],"communities":[],"structurePending":false,"generatedTs":"2023-11-14T22:13:20.000Z"}
            """.utf8)

        try await store.writeTopologySnapshot(estate: estate, generatedAt: generatedAt, payload: payload)

        let result = try await store.latestTopologySnapshot(estate: estate)
        let roundtripped = try #require(result, "Expected non-nil snapshot after write")
        #expect(roundtripped == payload, "Stored payload must round-trip verbatim")
    }

    // MARK: Topology fingerprint persist / load round-trip

    @Test("writeTopologySnapshot persists the fingerprint and loadTopologyFingerprint returns it")
    func topologyFingerprintRoundTrip() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let estate = "estate-topology-fp-001"
        let generatedAt = Date(timeIntervalSince1970: 1_700_000_000.0)
        let payload = Data(#"{"nodes":[],"edges":[],"communities":[],"structurePending":false,"generatedTs":"x"}"#.utf8)
        let fingerprint = "3:1:0:0:0:42:7:18446744073709551615"

        // No fingerprint persisted yet → load returns nil.
        let before = try await store.loadTopologyFingerprint(estate: estate)
        #expect(before == nil, "No fingerprint should exist before the first write")

        try await store.writeTopologySnapshot(
            estate: estate, generatedAt: generatedAt, payload: payload, fingerprint: fingerprint)

        let after = try await store.loadTopologyFingerprint(estate: estate)
        #expect(after == fingerprint, "Persisted fingerprint must round-trip verbatim")
    }

    @Test("writeTopologySnapshot without a fingerprint leaves the column null")
    func topologyFingerprintNullWhenOmitted() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let estate = "estate-topology-fp-002"
        let generatedAt = Date(timeIntervalSince1970: 1_700_000_000.0)
        let payload = Data(#"{"nodes":[],"structurePending":false}"#.utf8)

        // Omit the fingerprint argument, which defaults to nil.
        try await store.writeTopologySnapshot(estate: estate, generatedAt: generatedAt, payload: payload)

        let fp = try await store.loadTopologyFingerprint(estate: estate)
        #expect(fp == nil, "Omitted fingerprint must read back as nil (null column)")
    }

    @Test("a later write updates the persisted fingerprint")
    func topologyFingerprintLatestWins() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let estate = "estate-topology-fp-003"
        let payload = Data(#"{"structurePending":false}"#.utf8)
        let t1 = Date(timeIntervalSince1970: 1_000_000.0)
        let t2 = Date(timeIntervalSince1970: 2_000_000.0)

        try await store.writeTopologySnapshot(estate: estate, generatedAt: t1, payload: payload, fingerprint: "fp-old")
        try await store.writeTopologySnapshot(estate: estate, generatedAt: t2, payload: payload, fingerprint: "fp-new")

        let fp = try await store.loadTopologyFingerprint(estate: estate)
        #expect(fp == "fp-new", "Latest write must supersede the previous fingerprint")
    }

    // MARK: Topology snapshot latest-wins upsert

    @Test("writeTopologySnapshot overwrites the previous snapshot for the same estate")
    func topologySnapshotLatestWins() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let estate = "estate-topology-002"
        let firstPayload = Data("first-payload".utf8)
        let secondPayload = Data("second-payload".utf8)

        let t1 = Date(timeIntervalSince1970: 1_000_000.0)
        let t2 = Date(timeIntervalSince1970: 2_000_000.0)

        try await store.writeTopologySnapshot(estate: estate, generatedAt: t1, payload: firstPayload)
        try await store.writeTopologySnapshot(estate: estate, generatedAt: t2, payload: secondPayload)

        // Latest-wins: only secondPayload survives.
        let result = try await store.latestTopologySnapshot(estate: estate)
        let got = try #require(result)
        #expect(got == secondPayload, "Second write must supersede the first")
    }

    // MARK: Topology snapshot per-estate isolation

    @Test("topology snapshots for different estates are independent")
    func topologySnapshotPerEstateIsolation() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let estateA = "estate-topology-A"
        let estateB = "estate-topology-B"
        let payloadA = Data("payload-A".utf8)
        let payloadB = Data("payload-B".utf8)
        let generatedAt = Date(timeIntervalSince1970: 1_000_000.0)

        try await store.writeTopologySnapshot(estate: estateA, generatedAt: generatedAt, payload: payloadA)
        try await store.writeTopologySnapshot(estate: estateB, generatedAt: generatedAt, payload: payloadB)

        let gotA = try await store.latestTopologySnapshot(estate: estateA)
        let gotB = try await store.latestTopologySnapshot(estate: estateB)

        #expect(try #require(gotA) == payloadA, "Estate A payload must be isolated")
        #expect(try #require(gotB) == payloadB, "Estate B payload must be isolated")
    }

    @Test("nil estate returns the newest snapshot across all estates")
    func topologySnapshotNilEstateReturnsNewest() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Two estates, B generated later — the dashboard's default ("all")
        // view reads with nil and must get B's payload.
        try await store.writeTopologySnapshot(
            estate: "estate-older", generatedAt: Date(timeIntervalSince1970: 1_000_000.0),
            payload: Data("payload-older".utf8))
        try await store.writeTopologySnapshot(
            estate: "estate-newer", generatedAt: Date(timeIntervalSince1970: 2_000_000.0),
            payload: Data("payload-newer".utf8))

        let got = try await store.latestTopologySnapshot(estate: nil)
        #expect(try #require(got) == Data("payload-newer".utf8),
                "nil estate must return the newest generated_at across estates")
    }

    @Test("nil estate: newest wins regardless of write order")
    func topologySnapshotNilEstateNewestWinsRegardlessOfOrder() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Newer row written first. SQLite reads generated_at as .timestamp;
        // the reader's .text arm is defensive. Comparing instants must select
        // the newest row regardless of write order.
        try await store.writeTopologySnapshot(
            estate: "estate-newer", generatedAt: Date(timeIntervalSince1970: 2_000_000.0),
            payload: Data("payload-newer".utf8))
        try await store.writeTopologySnapshot(
            estate: "estate-older", generatedAt: Date(timeIntervalSince1970: 1_000_000.0),
            payload: Data("payload-older".utf8))

        let got = try await store.latestTopologySnapshot(estate: nil)
        #expect(try #require(got) == Data("payload-newer".utf8),
                "newest generated_at must win even when the newer row is written first")
    }

    @Test("nil estate tie selects the smallest estate written first")
    func topologySnapshotNilEstateTieSmallestEstateWrittenFirst() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Equal timestamps choose the bytewise smallest estate, even when written first.
        let generatedAt = Date(timeIntervalSince1970: 1_500_000.0)
        try await store.writeTopologySnapshot(
            estate: "estate-a", generatedAt: generatedAt, payload: Data("payload-a".utf8))
        try await store.writeTopologySnapshot(
            estate: "estate-b", generatedAt: generatedAt, payload: Data("payload-b".utf8))

        let got = try await store.latestTopologySnapshot(estate: nil)
        #expect(got == Data("payload-a".utf8),
                "equal generated_at must select the estate with the smallest UTF-8 bytes")
    }

    @Test("nil estate tie selects the smallest estate written last")
    func topologySnapshotNilEstateTieSmallestEstateWrittenLast() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Equal timestamps choose the bytewise smallest estate, even when written last.
        let generatedAt = Date(timeIntervalSince1970: 1_500_000.0)
        try await store.writeTopologySnapshot(
            estate: "estate-b", generatedAt: generatedAt, payload: Data("payload-b".utf8))
        try await store.writeTopologySnapshot(
            estate: "estate-a", generatedAt: generatedAt, payload: Data("payload-a".utf8))

        let got = try await store.latestTopologySnapshot(estate: nil)
        #expect(got == Data("payload-a".utf8),
                "equal generated_at must select the estate with the smallest UTF-8 bytes")
    }

    @Test("nil estate tie orders estates by UTF-8 bytes")
    func topologySnapshotNilEstateTieOrdersEstatesByUtf8Bytes() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Canonically equivalent estates still sort by their distinct UTF-8 bytes.
        let nfcEstate = "\u{e9}"
        let nfdEstate = "e\u{301}"
        #expect(Array(nfcEstate.utf8) != Array(nfdEstate.utf8),
                "the UTF-8 tie rule requires distinct byte sequences for these estates")
        let generatedAt = Date(timeIntervalSince1970: 1_500_000.0)
        try await store.writeTopologySnapshot(
            estate: nfcEstate, generatedAt: generatedAt, payload: Data("payload-nfc".utf8))
        try await store.writeTopologySnapshot(
            estate: nfdEstate, generatedAt: generatedAt, payload: Data("payload-nfd".utf8))

        let got = try await store.latestTopologySnapshot(estate: nil)
        #expect(got == Data("payload-nfd".utf8),
                "equal generated_at must select NFD because 0x65 precedes 0xC3 in UTF-8 byte order")
    }

    @Test("nil estate returns nil when no snapshots exist")
    func topologySnapshotNilEstateEmptyStore() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }
        let got = try await store.latestTopologySnapshot(estate: nil)
        #expect(got == nil)
    }

    // MARK: Topology snapshot missing estate returns nil

    @Test("latestTopologySnapshot returns nil for unknown estate")
    func topologySnapshotMissingReturnsNil() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let result = try await store.latestTopologySnapshot(estate: "no-such-estate")
        #expect(result == nil, "Unknown estate must return nil")
    }

    // MARK: queryMetricAggregatesByDropbox — aggregate query correctness

    @Test("queryMetricAggregatesByDropbox returns correct count and lastTs per dropbox")
    func metricAggregatesByDropbox() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let idA = "dropbox-A"
        let idB = "dropbox-B"
        let idC = "dropbox-C"   // intentionally no rows

        // Insert 3 rows for A (t=100, 200, 300) and 2 rows for B (t=50, 150).
        // The highest ts values are 300 for A and 150 for B.
        let tsA: [Double] = [100, 200, 300]
        let tsB: [Double] = [50, 150]
        for ts in tsA {
            try await store.insertMetric(name: "m", value: 1.0, tags: [:], ts: ts, dropboxID: idA)
        }
        for ts in tsB {
            try await store.insertMetric(name: "m", value: 1.0, tags: [:], ts: ts, dropboxID: idB)
        }

        let aggregates = try await store.queryMetricAggregatesByDropbox(
            forDropboxIDs: [idA, idB, idC]
        )

        #expect(aggregates.count == 3, "Must return one aggregate per requested dropbox")

        // Dropbox A: 3 rows, lastTs ISO-8601 for epoch 300.
        let a = try #require(aggregates.first(where: { $0.dropboxID == idA }),
                             "Aggregate for dropbox A must be present")
        #expect(a.metricCount == 3, "Dropbox A must have 3 rows; got \(a.metricCount)")
        #expect(a.lastMetricTs != nil, "Dropbox A lastMetricTs must be non-nil")

        // Dropbox B: 2 rows.
        let b = try #require(aggregates.first(where: { $0.dropboxID == idB }),
                             "Aggregate for dropbox B must be present")
        #expect(b.metricCount == 2, "Dropbox B must have 2 rows; got \(b.metricCount)")

        // Dropbox C: 0 rows, lastTs nil.
        let c = try #require(aggregates.first(where: { $0.dropboxID == idC }),
                             "Aggregate for dropbox C must be present even with 0 rows")
        #expect(c.metricCount == 0, "Dropbox C must have 0 rows; got \(c.metricCount)")
        #expect(c.lastMetricTs == nil, "Dropbox C lastMetricTs must be nil when no rows exist")

        // Verify that lastTs for A corresponds to the highest ts (300s epoch).
        // ISO-8601 strings are lexicographically sortable so ts-300 > ts-100.
        if let aTs = a.lastMetricTs, let bTs = b.lastMetricTs {
            // epoch 300 (A) > epoch 150 (B) → A's lastTs must compare greater.
            #expect(aTs > bTs, "lastMetricTs for A (t=300) must be newer than B (t=150); got A=\(aTs), B=\(bTs)")
        }
    }

    @Test("queryMetricAggregatesByDropbox returns empty for empty input")
    func metricAggregatesByDropboxEmptyInput() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let result = try await store.queryMetricAggregatesByDropbox(forDropboxIDs: [])
        #expect(result.isEmpty, "Empty input must return empty result")
    }

    // MARK: queryLatestMetricsByNamesAndDropboxes — per-pair latest-row query

    /// 16 rows across 4 (name, dropboxID) pairs: the result must hold one row
    /// per group, not one per stored row.
    @Test("queryLatestMetricsByNamesAndDropboxes returns one row per group, not table size")
    func latestMetricsByNamesAndDropboxesGroupCount() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        // Seed 16 rows across 2 names × 2 dropboxes (4 rows per pair).
        // Row timestamps are sequential (ts=1, 2, ..., 16).
        // The most-recent row per (name, dropboxID) is the one with the highest ts.
        let names: [String] = ["metric.a", "metric.b"]
        let dropboxes: [String] = ["dropbox-1", "dropbox-2"]
        var ts = 1.0
        let rowsPerGroup = 4
        for name in names {
            for dropbox in dropboxes {
                for _ in 0..<rowsPerGroup {
                    try await store.insertMetric(
                        name: name, value: ts, tags: ["group": "\(name):\(dropbox)"],
                        ts: ts, dropboxID: dropbox
                    )
                    ts += 1
                }
            }
        }

        let result = try await store.queryLatestMetricsByNamesAndDropboxes(
            Set(names), dropboxIDs: dropboxes
        )

        // Must return exactly 4 rows (one per group); a per-row result holds 16 and fails.
        #expect(
            result.count == names.count * dropboxes.count,
            "Must return one row per (name, dropboxID) pair; got \(result.count)"
        )

        // Verify each row is the LATEST (highest ts) for its group.
        // The last row inserted for each (name, dropboxID) has the highest value.
        for name in names {
            for dropbox in dropboxes {
                let row = result.first(where: { $0.name == name && $0.dropboxID == dropbox })
                let r = try #require(row, "Row for (\(name), \(dropbox)) must be present")
                // Compare against the group's max ts rather than a hard-coded value.
                let allForGroup = try await store.queryMetricsByNames(Set([name]), dropboxID: dropbox)
                let maxTs = allForGroup.max(by: { $0.ts < $1.ts })?.ts
                #expect(r.ts == maxTs, "Latest row for (\(name), \(dropbox)) must have max ts; got \(r.ts)")
            }
        }
    }

    @Test("queryLatestMetricsByNamesAndDropboxes returns empty for empty inputs")
    func latestMetricsByNamesAndDropboxesEmptyInputs() async throws {
        let store = try await makeStore()
        defer { Task { await store.close() } }

        let emptyNames = try await store.queryLatestMetricsByNamesAndDropboxes(
            [], dropboxIDs: ["dropbox-1"]
        )
        #expect(emptyNames.isEmpty, "Empty names must yield empty result")

        let emptyDropboxes = try await store.queryLatestMetricsByNamesAndDropboxes(
            ["metric.a"], dropboxIDs: []
        )
        #expect(emptyDropboxes.isEmpty, "Empty dropboxIDs must yield empty result")
    }

    // MARK: Schema migrations (v3, v4, and v5 to v6)

    /// Seed a database at v3 (all StatsStore tables present up through
    /// topology_fingerprint, but WITHOUT idx_metric_samples_dropbox_id).
    /// Uses the same vendored SQLCipher engine as PersistenceKitSQLite —
    /// opening an unencrypted DB with SQLCipher is always valid (no-key mode).
    private func seedV3Database(at url: URL) throws {
        let db = try openGatedRawConnection(url.path)
        defer { sqlite3_close(db) }

        // DDL that produces the v3 state of ObserverSink:
        //   - _storagekit_migrations table with its v3 version row
        //   - metric_samples, event_samples, control tables
        //   - topology_snapshots with its topology_fingerprint column
        //   - idx_metric_samples_ts and idx_event_samples_ts indexes
        //   - no idx_metric_samples_dropbox_id index
        let statements: [String] = [
            """
            CREATE TABLE "_storagekit_migrations" (
              "kit_id" TEXT NOT NULL,
              "version" INTEGER NOT NULL,
              "applied_at" TEXT NOT NULL,
              PRIMARY KEY ("kit_id")
            )
            """,
            "INSERT INTO \"_storagekit_migrations\" (\"kit_id\", \"version\", \"applied_at\") VALUES ('ObserverSink', 3, '2026-01-01T00:00:00Z')",
            """
            CREATE TABLE "metric_samples" (
              "row_id" TEXT NOT NULL,
              "name" TEXT NOT NULL,
              "value" REAL NOT NULL,
              "tags" TEXT NOT NULL,
              "ts" TEXT NOT NULL,
              "dropbox_id" TEXT NOT NULL,
              PRIMARY KEY ("row_id")
            )
            """,
            """
            CREATE TABLE "event_samples" (
              "row_id" TEXT NOT NULL,
              "kind" TEXT NOT NULL,
              "noun_type" INTEGER NOT NULL,
              "estate_row_id" TEXT NOT NULL,
              "estate" TEXT NOT NULL,
              "ts" TEXT NOT NULL,
              "dropbox_id" TEXT NOT NULL,
              PRIMARY KEY ("row_id")
            )
            """,
            """
            CREATE TABLE "control" (
              "key" TEXT NOT NULL,
              "value" TEXT NOT NULL,
              PRIMARY KEY ("key")
            )
            """,
            // topology_snapshots with its topology_fingerprint column.
            """
            CREATE TABLE "topology_snapshots" (
              "estate" TEXT NOT NULL,
              "generated_at" TEXT NOT NULL,
              "payload" TEXT NOT NULL,
              "topology_fingerprint" TEXT,
              PRIMARY KEY ("estate")
            )
            """,
            // Only the ts indexes: no dropbox_id index.
            "CREATE INDEX \"idx_metric_samples_ts\" ON \"metric_samples\" (\"ts\")",
            "CREATE INDEX \"idx_event_samples_ts\" ON \"event_samples\" (\"ts\")",
        ]

        for sql in statements {
            var errmsg: UnsafeMutablePointer<CChar>?
            let rc = sqlite3_exec(db, sql, nil, nil, &errmsg)
            if rc != SQLITE_OK {
                let msg = errmsg.map { String(cString: $0) } ?? "rc=\(rc)"
                sqlite3_free(errmsg)
                throw StatsStoreTestError.seedFailed("DDL failed: \(msg) — \(sql.prefix(60))")
            }
        }
    }

    /// Seed a database at v4 (all v3 tables plus idx_metric_samples_dropbox_id,
    /// version row = 4). Used by the v4→v6 migration test.
    private func seedV4Database(at url: URL) throws {
        // Start from v3 state.
        try seedV3Database(at: url)

        // Advance to v4: update version + add the single-column dropbox_id index.
        let db = try openGatedRawConnection(url.path)
        defer { sqlite3_close(db) }

        let statements: [String] = [
            "UPDATE \"_storagekit_migrations\" SET version = 4, applied_at = '2026-01-02T00:00:00Z' WHERE kit_id = 'ObserverSink'",
            "CREATE INDEX \"idx_metric_samples_dropbox_id\" ON \"metric_samples\" (\"dropbox_id\")",
        ]
        for sql in statements {
            var errmsg: UnsafeMutablePointer<CChar>?
            let rc = sqlite3_exec(db, sql, nil, nil, &errmsg)
            if rc != SQLITE_OK {
                let msg = errmsg.map { String(cString: $0) } ?? "rc=\(rc)"
                sqlite3_free(errmsg)
                throw StatsStoreTestError.seedFailed("v4 seed DDL failed: \(msg) — \(sql.prefix(60))")
            }
        }
    }

    /// Seed a database at v5 (all v4 tables and indices, with the single-column
    /// dropbox_id index replaced by idx_metric_samples_dropbox_name_ts, version
    /// row = 5). Used by the v5→v6 migration test.
    private func seedV5Database(at url: URL) throws {
        // Start from v4 state.
        try seedV4Database(at: url)

        // Advance to v5: update the version, drop the single-column index, add the composite.
        let db = try openGatedRawConnection(url.path)
        defer { sqlite3_close(db) }

        let statements: [String] = [
            "UPDATE \"_storagekit_migrations\" SET version = 5, applied_at = '2026-01-03T00:00:00Z' WHERE kit_id = 'ObserverSink'",
            "DROP INDEX \"idx_metric_samples_dropbox_id\"",
            "CREATE INDEX \"idx_metric_samples_dropbox_name_ts\" ON \"metric_samples\" (\"dropbox_id\", \"name\", \"ts\")",
        ]
        for sql in statements {
            var errmsg: UnsafeMutablePointer<CChar>?
            let rc = sqlite3_exec(db, sql, nil, nil, &errmsg)
            if rc != SQLITE_OK {
                let msg = errmsg.map { String(cString: $0) } ?? "rc=\(rc)"
                sqlite3_free(errmsg)
                throw StatsStoreTestError.seedFailed("v5 seed DDL failed: \(msg) — \(sql.prefix(60))")
            }
        }
    }

    /// Insert one `metric_samples` row with raw SQL, in the column layout and the
    /// ISO-8601 UTC millisecond timestamp form the store writes. The values are
    /// fixed test literals, so interpolating them into the statement is safe.
    private func seedMetricRow(
        at url: URL,
        rowID: String,
        name: String,
        value: Double,
        ts: String,
        dropboxID: String
    ) throws {
        let db = try openGatedRawConnection(url.path)
        defer { sqlite3_close(db) }
        let sql = """
            INSERT INTO "metric_samples" ("row_id", "name", "value", "tags", "ts", "dropbox_id")
            VALUES ('\(rowID)', '\(name)', \(value), '{}', '\(ts)', '\(dropboxID)')
            """
        var errmsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errmsg)
        if rc != SQLITE_OK {
            let msg = errmsg.map { String(cString: $0) } ?? "rc=\(rc)"
            sqlite3_free(errmsg)
            throw StatsStoreTestError.seedFailed("metric row insert failed: \(msg)")
        }
    }

    /// Read the stored ObserverSink migration version, `nil` when no row exists.
    private func readStoredSchemaVersion(at url: URL) throws -> Int32? {
        let db = try openGatedRawConnection(url.path)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT version FROM \"_storagekit_migrations\" WHERE kit_id = 'ObserverSink'"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StatsStoreTestError.seedFailed("migration version query failed to prepare")
        }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_int(stmt, 0)
    }

    /// Read the names of every index on `metric_samples`, excluding the implicit
    /// `sqlite_autoindex_*` indices that back the PRIMARY KEY on `row_id`.
    private func readMetricSampleIndexNames(at url: URL) throws -> Set<String> {
        let db = try openGatedRawConnection(url.path)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
            SELECT name FROM sqlite_master
            WHERE type = 'index' AND tbl_name = 'metric_samples'
              AND name NOT GLOB 'sqlite_autoindex_*'
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StatsStoreTestError.seedFailed("metric_samples index query failed to prepare")
        }
        var names: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let text = sqlite3_column_text(stmt, 0) {
                names.insert(String(cString: text))
            }
        }
        return names
    }

    /// Return the `detail` column of each EXPLAIN QUERY PLAN row for `sql`,
    /// run against the database at `url`.
    private func queryPlanDetails(at url: URL, sql: String) throws -> [String] {
        let db = try openGatedRawConnection(url.path)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "EXPLAIN QUERY PLAN " + sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StatsStoreTestError.seedFailed("EXPLAIN QUERY PLAN failed to prepare: \(sql)")
        }
        var details: [String] = []
        // EXPLAIN QUERY PLAN rows are (id, parent, notused, detail); detail is column 3.
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let text = sqlite3_column_text(stmt, 3) {
                details.append(String(cString: text))
            }
        }
        return details
    }

    /// Verify that opening an existing v3 database through StatsStore applies
    /// the full migration chain (v3→v4→v5→v6): the stored version advances to 6,
    /// the result has the composite index and the name-only index, and no
    /// single-column dropbox_id index remains.
    @Test("v3 db migrates to v6 through full chain — composite and name indices present, old index absent")
    func v3DatabaseMigratesToV6() async throws {
        let url = makeTempURL()

        // Build the v3 seed DB.
        try seedV3Database(at: url)

        // Open via StatsStore — the migration runner applies v3→v4, v4→v5, then v5→v6.
        let store = try StatsStore(url: url)
        try await store.open()
        await store.close()

        // Re-open with raw SQLCipher to inspect the final DB state.
        let db = try openGatedRawConnection(url.path)
        defer { sqlite3_close(db) }

        // 1. Version must be 6.
        var storedVersion: Int32 = 0
        let verSQL = "SELECT version FROM \"_storagekit_migrations\" WHERE kit_id = 'ObserverSink'"
        var vStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, verSQL, -1, &vStmt, nil) == SQLITE_OK,
           sqlite3_step(vStmt) == SQLITE_ROW {
            storedVersion = sqlite3_column_int(vStmt, 0)
        }
        sqlite3_finalize(vStmt)
        #expect(storedVersion == 6, "v3 db migrated through chain must reach version 6; got \(storedVersion)")

        // 2. Composite index must be present.
        var compositeFound = false
        let compSQL = "SELECT name FROM sqlite_master WHERE type='index' AND name='idx_metric_samples_dropbox_name_ts'"
        var cStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, compSQL, -1, &cStmt, nil) == SQLITE_OK,
           sqlite3_step(cStmt) == SQLITE_ROW {
            compositeFound = true
        }
        sqlite3_finalize(cStmt)
        #expect(compositeFound, "composite index idx_metric_samples_dropbox_name_ts must exist after v3→v6 chain")

        // 3. Old single-column index must be gone (dropped by v4→v5 migration).
        var oldIndexGone = true
        let oldSQL = "SELECT name FROM sqlite_master WHERE type='index' AND name='idx_metric_samples_dropbox_id'"
        var oStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, oldSQL, -1, &oStmt, nil) == SQLITE_OK,
           sqlite3_step(oStmt) == SQLITE_ROW {
            oldIndexGone = false
        }
        sqlite3_finalize(oStmt)
        #expect(oldIndexGone, "old index idx_metric_samples_dropbox_id must be dropped by v4→v5 migration")

        // 4. The full metric_samples index set is the three the v6 schema declares.
        // The name-only index is added by the v5→v6 migration.
        #expect(try readMetricSampleIndexNames(at: url) == v6MetricSampleIndexNames,
                "v3→v6 chain must leave exactly the v6 metric_samples indices")
    }

    /// Verify that opening an existing v4 database through StatsStore applies
    /// the v4→v5 and v5→v6 migrations: advances the stored version to 6, drops
    /// the single-column index, creates the composite index, and adds the
    /// name-only index.
    @Test("v4→v6 migration drops old index and adds composite and name indices")
    func v4ToV6MigrationAddsCompositeIndex() async throws {
        let url = makeTempURL()

        // Build the v4 seed DB (v3 base + single-column dropbox_id index, version=4).
        try seedV4Database(at: url)

        // Open via StatsStore — the migration runner detects version=4 < 6 and
        // applies the v4→v5 step (DROP INDEX + CREATE INDEX), then the v5→v6 step
        // (CREATE INDEX idx_metric_samples_name_ts).
        let store = try StatsStore(url: url)
        try await store.open()
        await store.close()

        // Re-open with raw SQLCipher to inspect the migrated DB state.
        let db = try openGatedRawConnection(url.path)
        defer { sqlite3_close(db) }

        // 1. Version must now be 6.
        var storedVersion: Int32 = 0
        let verSQL = "SELECT version FROM \"_storagekit_migrations\" WHERE kit_id = 'ObserverSink'"
        var vStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, verSQL, -1, &vStmt, nil) == SQLITE_OK,
           sqlite3_step(vStmt) == SQLITE_ROW {
            storedVersion = sqlite3_column_int(vStmt, 0)
        }
        sqlite3_finalize(vStmt)
        #expect(storedVersion == 6, "v4→v6 migration chain must record version 6 in _storagekit_migrations; got \(storedVersion)")

        // 2. Composite index must be present after migration.
        var compositeFound = false
        let compSQL = "SELECT name FROM sqlite_master WHERE type='index' AND name='idx_metric_samples_dropbox_name_ts'"
        var cStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, compSQL, -1, &cStmt, nil) == SQLITE_OK,
           sqlite3_step(cStmt) == SQLITE_ROW {
            compositeFound = true
        }
        sqlite3_finalize(cStmt)
        #expect(compositeFound, "v4→v5 migration must create idx_metric_samples_dropbox_name_ts")

        // 3. Old single-column index must be absent after migration.
        var oldIndexGone = true
        let oldSQL = "SELECT name FROM sqlite_master WHERE type='index' AND name='idx_metric_samples_dropbox_id'"
        var oStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, oldSQL, -1, &oStmt, nil) == SQLITE_OK,
           sqlite3_step(oStmt) == SQLITE_ROW {
            oldIndexGone = false
        }
        sqlite3_finalize(oStmt)
        #expect(oldIndexGone, "v4→v5 migration must drop idx_metric_samples_dropbox_id")

        // 4. The full metric_samples index set is the three the v6 schema declares.
        #expect(try readMetricSampleIndexNames(at: url) == v6MetricSampleIndexNames,
                "v4→v6 chain must leave exactly the v6 metric_samples indices")
    }

    /// Verify that opening an existing v5 database through StatsStore applies the
    /// v5→v6 migration: advances the stored version to 6 and creates the
    /// name-only index, while the composite index and the seeded rows are kept.
    @Test("v5→v6 migration adds name-only index, keeps existing indices and rows")
    func v5ToV6MigrationAddsNameIndex() async throws {
        let url = makeTempURL()

        // Build the v5 seed DB (v4 base with the composite index, version=5).
        try seedV5Database(at: url)
        let v5MetricSampleIndexNames: Set<String> = [
            "idx_metric_samples_ts",
            "idx_metric_samples_dropbox_name_ts",
        ]
        #expect(try readMetricSampleIndexNames(at: url) == v5MetricSampleIndexNames,
                "v5 seed must carry only the ts and composite indices before migration")

        // Insert one row with raw SQL in the v5 layout so the migrated store has
        // data to read back. The ts literal uses the same ISO-8601 UTC millisecond
        // form the store writes.
        try seedMetricRow(at: url, rowID: "6F1B6A2E-0C1D-4E5F-8A9B-0C1D2E3F4A5B",
                          name: "metric.alpha", value: 1.5,
                          ts: "2026-01-01T00:00:00.000Z", dropboxID: "dropbox-a")

        // Open via StatsStore — the runner detects version=5 < 6 and applies the
        // v5→v6 step (CREATE INDEX idx_metric_samples_name_ts).
        let store = try StatsStore(url: url)
        try await store.open()

        // The seeded row must still decode through the public read path.
        #expect(try await store.countMetrics() == 1, "seeded row must survive the v5→v6 migration")
        let rows = try await store.queryMetricsByNames(["metric.alpha"])
        #expect(rows.count == 1, "seeded row must be readable by name after migration")
        #expect(rows.first?.value == 1.5, "seeded row value must round-trip through migration")
        await store.close()

        #expect(try readStoredSchemaVersion(at: url) == 6,
                "v5→v6 migration must record version 6 in _storagekit_migrations")
        #expect(try readMetricSampleIndexNames(at: url) == v6MetricSampleIndexNames,
                "v5→v6 migration must leave exactly the v6 metric_samples indices")
    }

    // MARK: One-time monitoring migration on an existing store
    //
    // The three tests build the pre-existing state with raw SQL against a store that
    // StatsStore already created: open fresh, close, apply the setup statements, then
    // re-open through the public API. The three setups are: monitoring "0" with the
    // monitoring_source row deleted; monitoring "0" with source set to "default"; and
    // monitoring left at "1" with only the monitoring_source row deleted.

    /// Create a store at `url`, open it once so the schema and control rows
    /// exist, close it, then apply `statements` with a raw SQLCipher connection.
    private func prepareExistingStore(at url: URL, statements: [String]) async throws {
        let fresh = try StatsStore(url: url)
        try await fresh.open()
        await fresh.close()

        let db = try openGatedRawConnection(url.path)
        defer { sqlite3_close(db) }
        for sql in statements {
            var errmsg: UnsafeMutablePointer<CChar>?
            let rc = sqlite3_exec(db, sql, nil, nil, &errmsg)
            if rc != SQLITE_OK {
                let msg = errmsg.map { String(cString: $0) } ?? "rc=\(rc)"
                sqlite3_free(errmsg)
                throw StatsStoreTestError.seedFailed("control-row edit failed: \(msg) — \(sql)")
            }
        }
    }

    /// Read the raw `monitoring_source` control value, `nil` when the row is absent.
    private func readMonitoringSource(at url: URL) throws -> String? {
        let db = try openGatedRawConnection(url.path)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT value FROM control WHERE key = 'monitoring_source'"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StatsStoreTestError.seedFailed("monitoring_source query failed to prepare")
        }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else {
            return nil
        }
        return String(cString: text)
    }

    /// An existing store with monitoring "0" and NO monitoring_source row is an
    /// opt-out of unknown origin: open() must keep monitoring off and mark the
    /// source "unknown", and a further re-open must leave both unchanged.
    @Test("Existing store with monitoring off and no source stays off, source marked unknown")
    func monitoringOffWithoutSourcePreservedAsUnknown() async throws {
        let url = makeTempURL()
        try await prepareExistingStore(at: url, statements: [
            "UPDATE control SET value = '0' WHERE key = 'monitoring'",
            "DELETE FROM control WHERE key = 'monitoring_source'",
        ])

        // Second open: the no-source branch runs.
        let second = try StatsStore(url: url)
        try await second.open()
        #expect(try await second.isMonitoringEnabled() == false,
                "monitoring=0 with no source row must stay off after open()")
        await second.close()
        #expect(try readMonitoringSource(at: url) == "unknown",
                "open() must mark an indeterminate opt-out as source=unknown")

        // Third open: source is now "unknown", so no arm fires and nothing changes.
        let third = try StatsStore(url: url)
        try await third.open()
        #expect(try await third.isMonitoringEnabled() == false,
                "monitoring must still be off on the third open")
        await third.close()
        #expect(try readMonitoringSource(at: url) == "unknown",
                "source must still be unknown on the third open")
    }

    /// An existing store with monitoring "0" and source "default" is the state
    /// the one-time migration handles: open() must flip monitoring on and keep
    /// the source "default".
    @Test("Existing store with monitoring off and source default is flipped on")
    func monitoringOffWithDefaultSourceFlipsOn() async throws {
        let url = makeTempURL()
        try await prepareExistingStore(at: url, statements: [
            "UPDATE control SET value = '0' WHERE key = 'monitoring'",
            "UPDATE control SET value = 'default' WHERE key = 'monitoring_source'",
        ])

        let second = try StatsStore(url: url)
        try await second.open()
        #expect(try await second.isMonitoringEnabled() == true,
                "monitoring=0 with source=default must be flipped on by open()")
        await second.close()
        #expect(try readMonitoringSource(at: url) == "default",
                "source must remain default after the flip")
    }

    /// An existing store with monitoring "1" and NO monitoring_source row is an
    /// estate seeded before the source marker existed: open() must leave monitoring
    /// on and seed the source as "default", and a further re-open must leave both
    /// unchanged.
    @Test("Existing store with monitoring on and no source gets source default")
    func monitoringOnWithoutSourceSeedsDefault() async throws {
        let url = makeTempURL()
        try await prepareExistingStore(at: url, statements: [
            "DELETE FROM control WHERE key = 'monitoring_source'",
        ])

        // Second open: monitoring is "1" and the source row is absent, so the
        // source-seeding branch runs.
        let second = try StatsStore(url: url)
        try await second.open()
        #expect(try await second.isMonitoringEnabled() == true,
                "monitoring=1 must stay on after open()")
        await second.close()
        #expect(try readMonitoringSource(at: url) == "default",
                "open() must seed source=default when monitoring is on and the source row is absent")

        // Third open: source is now "default", so no arm fires and nothing changes.
        let third = try StatsStore(url: url)
        try await third.open()
        #expect(try await third.isMonitoringEnabled() == true,
                "monitoring must still be on on the third open")
        await third.close()
        #expect(try readMonitoringSource(at: url) == "default",
                "source must still be default on the third open")
    }
}

// Error type scoped to this test file to avoid clashing with production errors.
private enum StatsStoreTestError: Error {
    case seedFailed(String)
}
