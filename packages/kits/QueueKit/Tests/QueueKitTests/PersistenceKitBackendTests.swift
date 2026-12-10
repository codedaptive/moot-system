// PersistenceKitBackendTests.swift
//
// Covers the PersistenceKit backend's side of QUEUEKIT_SPEC I-3, B-1 to B-6
// and the retained checkpoints. Uses PersistenceKitInMemory as the backing
// Storage; the contract under test is the QueueKit/PersistenceKit
// integration, not the InMemory implementation itself.

import Testing
import Foundation
import SubstrateTypes
// ─────────────────────────────────────────────────────────────────
// DO NOT REIMPLEMENT SUBSTRATE MATH.
//
// Substrate primitives (SimHash, Hamming, HLC, and the rest) live in
// SubstrateTypes, SubstrateKernel, and SubstrateML. The inventory is in
// docs/engineering/HARNESS_REFERENCE.md.
// ─────────────────────────────────────────────────────────────────
import PersistenceKit
import PersistenceKitInMemory
@testable import QueueKit

@Suite("PersistenceKitBackend (QUEUEKIT_SPEC I-3, B-1 to B-6)")
struct PersistenceKitBackendTests {

    func makeBackend() async throws -> PersistenceKitBackend {
        let storage = InMemoryStorage(
            configuration: EstateConfiguration(
                estateID: UUID(),
                backend: .inMemory))
        try await PersistenceKitBackend.openSchema(on: storage)
        return PersistenceKitBackend(storage: storage)
    }

    @Test func checkpointCASIsRetainedAndNotRunnable() async throws {
        let backend = try await makeBackend()
        let queue = QueueKit(backend: backend)
        let store = try QueueCheckpointStore(queue: queue)
        let id = JobID.generate(), stream = StreamID(rawValue: "checkpoints")
        let stamp = HLC(physicalTime: 1, logicalCount: 0, nodeID: 1)
        let first = Data("first".utf8), second = Data("second".utf8)
        #expect(try await store.compareAndSwap(id: id, stream: stream, expected: nil, payload: first, stamp: stamp))
        #expect(!(try await store.compareAndSwap(id: id, stream: stream, expected: nil, payload: second, stamp: stamp)))
        #expect(try await store.compareAndSwap(id: id, stream: stream, expected: first, payload: second, stamp: stamp))
        #expect(!(try await store.compareAndSwap(id: id, stream: stream, expected: first, payload: first, stamp: stamp)))
        #expect(try await backend.drainAvailable(limit: 100_000).isEmpty)
        #expect(try await backend.completed(streamID: nil).isEmpty)
        let reopened = try QueueCheckpointStore(queue: QueueKit(backend: backend))
        #expect(try await reopened.read(id: id, stream: stream) == second)
    }

    /// Two streams may use the same checkpoint id (`state`, `cursor`): the row
    /// key is stream-qualified, so the second stream's first swap is an insert
    /// back its own payload.
    @Test func sameCheckpointIDOnTwoStreamsDoesNotCollide() async throws {
        let backend = try await makeBackend()
        let store = try QueueCheckpointStore(queue: QueueKit(backend: backend))
        let id = JobID(rawValue: "state")
        let refresh = StreamID(rawValue: "p05-container-refresh"), sweep = StreamID(rawValue: "anomaly-sweep-checkpoints")
        let stamp = HLC(physicalTime: 1, logicalCount: 0, nodeID: 1)
        #expect(try await store.compareAndSwap(id: id, stream: refresh, expected: nil, payload: Data("dirty".utf8), stamp: stamp))
        #expect(try await store.compareAndSwap(id: id, stream: sweep, expected: nil, payload: Data("cursor".utf8), stamp: stamp))
        #expect(try await store.read(id: id, stream: refresh) == Data("dirty".utf8))
        #expect(try await store.read(id: id, stream: sweep) == Data("cursor".utf8))
        #expect(try await store.delete(id: id, stream: sweep))
        #expect(try await store.read(id: id, stream: sweep) == nil)
        #expect(try await store.read(id: id, stream: refresh) == Data("dirty".utf8))
    }

    /// `commit` applies every write or none: a precondition that does not
    /// hold leaves every row as it was, including the unfenced writes queued
    /// beside it; a nil payload deletes.
    @Test func commitIsAllOrNothing() async throws {
        let store = try QueueCheckpointStore(queue: QueueKit(backend: try await makeBackend()))
        let summary = StreamID(rawValue: "summary"), details = StreamID(rawValue: "details")
        let stamp = HLC(physicalTime: 1, logicalCount: 0, nodeID: 1)
        func w(_ id: String, _ stream: StreamID, _ pre: QueueCheckpointWrite.Precondition, _ payload: String?) -> QueueCheckpointWrite {
            .init(id: JobID(rawValue: id), stream: stream, precondition: pre, payload: payload.map { Data($0.utf8) })
        }
        func read(_ id: String, _ stream: StreamID) async throws -> String? {
            try await store.read(id: JobID(rawValue: id), stream: stream).map { String(decoding: $0, as: UTF8.self) }
        }
        #expect(try await store.commit([w("lane", summary, .payload(nil), "v1"),
            w("s1|lane", details, .none, "m1"), w("s2|lane", details, .none, "m2")], stamp: stamp))
        // A stale fence: nothing lands, not even the unfenced rows.
        #expect(!(try await store.commit([w("s3|lane", details, .none, "m3"), w("s1|lane", details, .none, nil),
            w("lane", summary, .payload(Data("stale".utf8)), "v2")], stamp: stamp)))
        #expect(try await read("lane", summary) == "v1")
        #expect(try await read("s1|lane", details) == "m1")
        #expect(try await read("s3|lane", details) == nil)
        // An absent-expected row that exists is a stale fence too.
        #expect(!(try await store.commit([w("lane", summary, .payload(nil), "v2")], stamp: stamp)))
        // The current fence: replace, insert, and delete together.
        #expect(try await store.commit([w("lane", summary, .payload(Data("v1".utf8)), "v2"),
            w("s1|lane", details, .none, nil), w("s2|lane", details, .none, "m2b"), w("s3|lane", details, .none, "m3")], stamp: stamp))
        #expect(try await read("lane", summary) == "v2")
        #expect(try await read("s1|lane", details) == nil)
        #expect(try await read("s2|lane", details) == "m2b")
        #expect(try await store.commit([], stamp: stamp))
    }

    /// The prefix read returns exactly the rows whose id starts with the
    @Test func prefixReadReturnsOnlyMatchingIDs() async throws {
        let store = try QueueCheckpointStore(queue: QueueKit(backend: try await makeBackend()))
        let members = StreamID(rawValue: "members"), other = StreamID(rawValue: "other")
        let stamp = HLC(physicalTime: 1, logicalCount: 0, nodeID: 1)
        let rows = [("a|lane:1", members), ("a|lane:2", members), ("ab|lane:1", members), ("b|lane:1", members), ("a|lane:3", other)]
        #expect(try await store.commit(rows.map { .init(id: JobID(rawValue: $0.0), stream: $0.1, payload: Data($0.0.utf8)) }, stamp: stamp))
        let found = try await store.payloads(stream: members, idPrefix: "a|")
        #expect(found.map(\.id.rawValue) == ["a|lane:1", "a|lane:2"])
        #expect(found.allSatisfy { Data($0.id.rawValue.utf8) == $0.payload })
        #expect(try await store.payloads(stream: members, idPrefix: "c|").isEmpty)
    }

    /// The keyed read returns only the named checkpoints of the named stream,
    /// across more than one query chunk, including a legacy bare-id row, and
    /// omits absent ids. `hasCheckpoint` answers the prefix probe per stream.
    // slow: 451 checkpoints is the smallest seed that splits payloadsByID: the 450-id keyed-read idsPerQuery (Sources/QueueKit/QueueCheckpointStore.swift:261) plus one.
    // Its cost is PersistenceKit InMemory (copy-on-write snapshot, then touched table and index copied on first write, InMemoryStorage.swift:477,1559; linear IN-list checks per candidate row, PredicateEvaluator.swift:99), reported to that lane (QueueKit NOTE #9667).
    @Test func keyedPayloadReadAndPrefixProbe() async throws {
        let backend = try await makeBackend()
        let store = try QueueCheckpointStore(queue: QueueKit(backend: backend))
        let stream = StreamID(rawValue: "keyed"), other = StreamID(rawValue: "other")
        let stamp = HLC(physicalTime: 1, logicalCount: 0, nodeID: 1)
        // 451 is one more than the 450-id keyed-read chunk, idsPerQuery
        // (Sources/QueueKit/QueueCheckpointStore.swift:261; QUEUEKIT_SPEC.md:53).
        #expect(try await store.commit((0..<451).map { i in
            QueueCheckpointWrite(id: JobID(rawValue: "lane:\(i)"), stream: stream,
                precondition: .payload(nil), payload: Data("p\(i)".utf8))
        }, stamp: stamp))
        #expect(try await store.compareAndSwap(id: JobID(rawValue: "lane:5"), stream: other,
            expected: nil, payload: Data("other".utf8), stamp: stamp))
        _ = try await backend.storage.rowStore.insert(table: queueKitTableName, values: [
            "id": .text("bare"), "stream_id": .text(stream.rawValue), "physical_time": .int(1), "logical_count": .int(0),
            "node_id": .int(1), "priority": .int(50), "status": .text("checkpoint"), "payload": .blob(Data("legacy".utf8)),
            "extensions": .text("{}"),
        ])
        let asked = (0..<451).map { JobID(rawValue: "lane:\($0)") } + [JobID(rawValue: "bare"), JobID(rawValue: "absent"), JobID(rawValue: "lane:5")]
        let rows = try await store.payloadsByID(stream: stream, ids: asked)
        #expect(rows.count == 452)
        #expect(Dictionary(uniqueKeysWithValues: rows.map { ($0.id.rawValue, $0.payload) })["lane:5"] == Data("p5".utf8))
        #expect(Dictionary(uniqueKeysWithValues: rows.map { ($0.id.rawValue, $0.payload) })["bare"] == Data("legacy".utf8))
        #expect(try await store.payloadsByID(stream: stream, ids: []).isEmpty)
        #expect(try await store.hasCheckpoint(stream: stream, idPrefix: "lane:"))
        #expect(try await store.hasCheckpoint(stream: stream, idPrefix: "bar"))
        #expect(!(try await store.hasCheckpoint(stream: stream, idPrefix: "nope:")))
        #expect(!(try await store.hasCheckpoint(stream: StreamID(rawValue: "empty"), idPrefix: "lane:")))
    }

    /// A checkpoint row keyed by the bare id, not the stream-qualified key, is
    /// read, swapped and deleted under its stream.
    @Test func legacyBareIDCheckpointRowIsStillReachable() async throws {
        let backend = try await makeBackend()
        let stream = StreamID(rawValue: "fact-extraction-sweep")
        _ = try await backend.storage.rowStore.insert(table: queueKitTableName, values: [
            "id": .text("legacy"), "stream_id": .text(stream.rawValue), "physical_time": .int(1), "logical_count": .int(0),
            "node_id": .int(1), "priority": .int(50), "status": .text("checkpoint"), "payload": .blob(Data("old".utf8)),
            "extensions": .text("{\"retainedCheckpoint\":true}"),
        ])
        let store = try QueueCheckpointStore(queue: QueueKit(backend: backend))
        let id = JobID(rawValue: "legacy"), stamp = HLC(physicalTime: 2, logicalCount: 0, nodeID: 1)
        #expect(try await store.read(id: id, stream: stream) == Data("old".utf8))
        #expect(try await store.compareAndSwap(id: id, stream: stream, expected: Data("old".utf8), payload: Data("new".utf8), stamp: stamp))
        #expect(try await store.read(id: id, stream: stream) == Data("new".utf8))
        #expect(try await store.delete(id: id, stream: stream))
        #expect(try await store.read(id: id, stream: stream) == nil)
    }

    /// `delete` removes a retained checkpoint outright, so a permanently retired
    /// subject (an expunged source drawer) does not keep its checkpoint row forever.
    @Test func deleteRemovesRetainedCheckpoint() async throws {
        let backend = try await makeBackend()
        let queue = QueueKit(backend: backend)
        let store = try QueueCheckpointStore(queue: queue)
        let id = JobID.generate(), stream = StreamID(rawValue: "checkpoints")
        let stamp = HLC(physicalTime: 1, logicalCount: 0, nodeID: 1)
        let payload = Data("evidence".utf8)
        #expect(try await store.compareAndSwap(id: id, stream: stream, expected: nil, payload: payload, stamp: stamp))
        #expect(try await store.read(id: id, stream: stream) == payload)

        #expect(try await store.delete(id: id, stream: stream), "the row was present, so delete must report true")
        #expect(try await store.read(id: id, stream: stream) == nil,
            "the checkpoint must be gone, not merely marked done")

        // Idempotent: deleting an already-absent checkpoint is not an error.
        #expect(!(try await store.delete(id: id, stream: stream)),
            "deleting an absent checkpoint must report false, not throw")
    }

    /// `delete` must not touch a different job's checkpoint on the same
    /// exactly as `read` and `compareAndSwap` do.
    @Test func deleteIsScopedToExactID() async throws {
        let backend = try await makeBackend()
        let queue = QueueKit(backend: backend)
        let store = try QueueCheckpointStore(queue: queue)
        let stream = StreamID(rawValue: "checkpoints")
        let targetID = JobID.generate(), otherID = JobID.generate()
        let stamp = HLC(physicalTime: 1, logicalCount: 0, nodeID: 1)
        let payload = Data("evidence".utf8)

        #expect(try await store.compareAndSwap(id: targetID, stream: stream, expected: nil, payload: payload, stamp: stamp))
        #expect(try await store.compareAndSwap(id: otherID, stream: stream, expected: nil, payload: payload, stamp: stamp))

        _ = try await store.delete(id: targetID, stream: stream)

        #expect(try await store.read(id: targetID, stream: stream) == nil)
        #expect(try await store.read(id: otherID, stream: stream) == payload,
            "a different job on the same stream must survive")
    }

    @Test func writeThenDrain() async throws {
        let backend = try await makeBackend()
        let job = Job(
            id: JobID.generate(),
            streamID: StreamID(rawValue: "s"),
            submittedAt: HLC(physicalTime: 1, logicalCount: 0, nodeID: 1),
            priority: 50, payload: Data("p".utf8),
            extensions: ["k": .string("v")])
        try await backend.write(job)
        let claimed = try await backend.drainAvailable(limit: 100_000)
        #expect(claimed.count == 1)
        #expect(claimed[0].0.id == job.id)
        #expect(claimed[0].0.extensions == job.extensions)
    }

    @Test func drainOnEmpty() async throws {
        let backend = try await makeBackend()
        let claimed = try await backend.drainAvailable(limit: 100_000)
        #expect(claimed.isEmpty)
    }

    @Test func completeMovesToDone() async throws {
        let backend = try await makeBackend()
        let job = Job(
            id: JobID.generate(),
            streamID: StreamID(rawValue: "s"),
            submittedAt: HLC(physicalTime: 1, logicalCount: 0, nodeID: 1),
            priority: 50, payload: Data(), extensions: [:])
        try await backend.write(job)
        _ = try await backend.drainAvailable(limit: 100_000)
        try await backend.complete(
            job.id, status: .done, artifacts: [])
        let completed = try await backend.completed(streamID: nil)
        #expect(completed.count == 1)
        #expect(completed[0].id == job.id)
    }

    @Test func completeJobNotFound() async throws {
        let backend = try await makeBackend()
        do {
            try await backend.complete(
                JobID(rawValue: "deadbeef000000000000000000000000"),
                status: .done, artifacts: [])
            Issue.record("expected throw")
        } catch QueueError.jobNotFound {
            // expected
        }
    }

    @Test func completeRejectsRunning() async throws {
        let backend = try await makeBackend()
        do {
            try await backend.complete(
                JobID(rawValue: "x"),
                status: .running, artifacts: [])
            Issue.record("expected throw")
        } catch QueueError.invalidTerminalStatus {
            // expected
        }
    }

    // MARK: - Single-pass claim + batch complete-by-session

    private func makeJob(_ i: Int) -> Job {
        Job(
            id: JobID.generate(),
            streamID: StreamID(rawValue: "s"),
            submittedAt: HLC(physicalTime: 1_700_000_000_000 + Int64(i),
                             logicalCount: 0, nodeID: 1),
            priority: 50, payload: Data(), extensions: [:])
    }

    /// Single-pass claim: every job claimed in one drain shares ONE batch session
    /// (the bulk new→cur update tags them all), so the batch completes in one
    /// session-scoped update.
    @Test func drainSinglePassSharesOneSession() async throws {
        let backend = try await makeBackend()
        for i in 0..<5 { try await backend.write(makeJob(i)) }
        let claimed = try await backend.drainAvailable(limit: 100_000)
        #expect(claimed.count == 5)
        let s0 = claimed[0].1
        #expect(claimed.allSatisfy { $0.1 == s0 },
            "single-pass claim must tag the whole batch with one session")
        #expect(!s0.rawValue.isEmpty)
    }

    /// completeSession retires every still-"cur" job of a batch's session in one
    /// pass.
    @Test func completeSessionRetiresWholeBatch() async throws {
        let backend = try await makeBackend()
        for i in 0..<4 { try await backend.write(makeJob(i)) }
        let claimed = try await backend.drainAvailable(limit: 100_000)
        let session = claimed[0].1
        #expect(try await backend.inFlight().count == 4)

        let n = try await backend.completeSession(session, status: .done)
        #expect(n == 4, "completeSession must retire all 4 claimed jobs")
        #expect(try await backend.inFlight().isEmpty)
        #expect(try await backend.completed(streamID: nil).count == 4)
    }

    /// completeSession is session-scoped: completing one batch's session leaves a
    /// second batch (different session) in flight.
    @Test func completeSessionLeavesOtherSessions() async throws {
        let backend = try await makeBackend()
        try await backend.write(makeJob(1))
        let first = try await backend.drainAvailable(limit: 100_000)
        let sessionA = first[0].1

        try await backend.write(makeJob(2))
        let second = try await backend.drainAvailable(limit: 100_000)
        let sessionB = second[0].1
        #expect(sessionA != sessionB, "distinct drains → distinct sessions")

        let n = try await backend.completeSession(sessionA, status: .done)
        #expect(n == 1)
        let inFlight = try await backend.inFlight()
        #expect(inFlight.count == 1, "session B job must remain in flight")
    }

    /// completeSession rejects a non-terminal status (as complete() does).
    @Test func completeSessionRejectsNonTerminal() async throws {
        let backend = try await makeBackend()
        try await backend.write(makeJob(1))
        let claimed = try await backend.drainAvailable(limit: 100_000)
        do {
            _ = try await backend.completeSession(claimed[0].1, status: .running)
            Issue.record("expected throw")
        } catch QueueError.invalidTerminalStatus {
            // expected
        }
    }

    /// Concurrent drainers never double-claim a job. Eight tasks drain the same
    /// backend at once; the single-pass bulk update atomically flips new→cur, so
    /// each job is claimed by exactly one session and the drainers partition the
    /// frontier with zero overlap.
    @Test func concurrentDrainersNoDoubleClaim() async throws {
        let backend = try await makeBackend()
        for i in 0..<200 { try await backend.write(makeJob(i)) }

        let claimed = await withTaskGroup(of: [(job: Job, sessionID: SessionID)].self) { group in
            for _ in 0..<8 {
                group.addTask { (try? await backend.drainAvailable(limit: 100_000)) ?? [] }
            }
            var all: [(job: Job, sessionID: SessionID)] = []
            for await batch in group { all.append(contentsOf: batch) }
            return all
        }

        let ids = claimed.map { $0.job.id }
        #expect(ids.count == 200, "every job claimed exactly once")
        #expect(Set(ids).count == ids.count, "duplicate claim detected across drainers")
    }

    /// Deterministic counterpart of `concurrentDrainersNoDoubleClaim`: four drainers are
    /// forced to read the same 200-row frontier before any flips it (see
    /// `ClaimReadGate`). The guarded flip gives each row to one session; the claim
    /// must return only what its session won. A claim that returns its read rows
    /// hands every drainer all 200 jobs, on every run.
    @Test func forcedOverlappingDrainersPartitionTheFrontier() async throws {
        let drainers = 4
        let inner = InMemoryStorage(
            configuration: EstateConfiguration(estateID: UUID(), backend: .inMemory))
        try await PersistenceKitBackend.openSchema(on: inner)
        let backend = PersistenceKitBackend(
            storage: GatedClaimStorage(inner: inner, gate: ClaimReadGate(arrivals: drainers)))
        for i in 0..<200 { try await backend.write(makeJob(i)) }

        let batches = try await withThrowingTaskGroup(
            of: [(job: Job, sessionID: SessionID)].self
        ) { group in
            for _ in 0..<drainers {
                group.addTask { try await backend.drainAvailable(limit: 100_000) }
            }
            var all: [[(job: Job, sessionID: SessionID)]] = []
            for try await batch in group { all.append(batch) }
            return all
        }

        let ids = batches.flatMap { $0.map(\.job.id) }
        #expect(ids.count == 200, "every job claimed exactly once across overlapping drainers")
        #expect(Set(ids).count == 200, "no job claimed twice, none missed")
        for batch in batches {
            #expect(Set(batch.map(\.sessionID)).count <= 1, "a drainer's batch shares one session")
            // HLC order holds after the unordered read-back (SPEC I-4).
            #expect(zip(batch, batch.dropFirst()).allSatisfy {
                $0.job.submittedAt < $1.job.submittedAt })
        }
        #expect(try await backend.inFlight().count == 200)
        #expect(try await backend.pendingCount() == 0)
    }

    /// At volume, one drain pass claims the whole frontier in a single batch
    /// session and completeSession retires it in one update.
    // slow: 901 jobs is the floor: InList.chunkSize of 900 (packages/kits/PersistenceKit/Sources/PersistenceKit/InListChunking.swift:26) plus one, crossing the claim chunk.
    // Its cost is PersistenceKit InMemory (copy-on-write snapshot, then touched table and index copied on first write, InMemoryStorage.swift:477,1559; linear IN-list checks per candidate row, PredicateEvaluator.swift:99), reported to that lane (QueueKit NOTE #9667).
    @Test func singlePassClaimAndCompleteAtVolume() async throws {
        let backend = try await makeBackend()
        _ = try await backend.writeBatch((0..<901).map { makeJob($0) })
        let drained = try await backend.drainAvailable(limit: 100_000)
        #expect(drained.count == 901, "one pass claims the whole frontier")
        let session = drained[0].1
        #expect(drained.allSatisfy { $0.1 == session }, "the whole batch shares one session")
        let n = try await backend.completeSession(session, status: .done)
        #expect(n == 901, "one update retires the whole batch")
        #expect(try await backend.inFlight().isEmpty)
    }

    // MARK: - pendingCount()

    @Test func pendingCountOnEmptyQueue() async throws {
        let backend = try await makeBackend()
        #expect(try await backend.pendingCount() == 0)
    }

    @Test func pendingCountReflectsWrittenJobs() async throws {
        let backend = try await makeBackend()
        let hlc = HLC(physicalTime: 1, logicalCount: 0, nodeID: 1)
        let j1 = Job(id: JobID.generate(), streamID: StreamID(rawValue: "s"),
                     submittedAt: hlc, priority: 50, payload: Data(), extensions: [:])
        let j2 = Job(id: JobID.generate(), streamID: StreamID(rawValue: "s"),
                     submittedAt: hlc, priority: 50, payload: Data(), extensions: [:])
        try await backend.write(j1)
        try await backend.write(j2)
        #expect(try await backend.pendingCount() == 2)
    }

    @Test func pendingCountDropsToZeroAfterDrain() async throws {
        let backend = try await makeBackend()
        let hlc = HLC(physicalTime: 1, logicalCount: 0, nodeID: 1)
        let job = Job(id: JobID.generate(), streamID: StreamID(rawValue: "s"),
                      submittedAt: hlc, priority: 50, payload: Data(), extensions: [:])
        try await backend.write(job)
        #expect(try await backend.pendingCount() == 1)
        _ = try await backend.drainAvailable(limit: 100_000)
        #expect(try await backend.pendingCount() == 0)
    }
}

// MARK: - Rendezvous storage for the forced-overlap claim test
//
// `concurrentDrainersNoDoubleClaim` depends on the executor interleaving two
// drainers inside each other's claim window; when one task finishes its whole
// claim before the next starts, a claim that returns its read rows instead of
// the rows it won passes by luck. This decorator removes the luck: the first
// `arrivals` reads of the queue table suspend AFTER reading until all have
// arrived, so every drainer holds the full "new" frontier before any flips it.
// Every later read passes straight through; everything else forwards to the
// wrapped InMemoryStorage.

/// The first `arrivals` queue-table reads wait for each other.
actor ClaimReadGate {
    private let arrivals: Int
    private var seen = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(arrivals: Int) { self.arrivals = arrivals }

    func pass(table: String) async {
        guard table == queueKitTableName, seen < arrivals else { return }
        seen += 1
        if seen == arrivals {
            for continuation in waiting { continuation.resume() }
            waiting.removeAll()
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
    }
}

/// Forwarding row store whose `query` reads, then passes the gate.
struct GatedClaimRowStore: RowStore {
    let inner: any RowStore
    let gate: ClaimReadGate

    func insert(table: String, values: [String: TypedValue]) async throws -> RowHandle {
        try await inner.insert(table: table, values: values)
    }
    func upsert(table: String, values: [String: TypedValue], conflictColumns: [String]) async throws -> RowHandle {
        try await inner.upsert(table: table, values: values, conflictColumns: conflictColumns)
    }
    func update(table: String, values: [String: TypedValue], where predicate: StoragePredicate) async throws -> Int {
        try await inner.update(table: table, values: values, where: predicate)
    }
    func delete(table: String, where predicate: StoragePredicate) async throws -> Int {
        try await inner.delete(table: table, where: predicate)
    }
    func query(
        table: String, where predicate: StoragePredicate?, orderBy: [OrderClause],
        limit: Int?, offset: Int?
    ) async throws -> [StorageRow] {
        // Read first, then wait: the drainer holds its snapshot of the
        // frontier while the others take theirs.
        let rows = try await inner.query(
            table: table, where: predicate, orderBy: orderBy, limit: limit, offset: offset)
        await gate.pass(table: table)
        return rows
    }
    func count(table: String, where predicate: StoragePredicate?) async throws -> Int {
        try await inner.count(table: table, where: predicate)
    }
}

/// Transaction view handing the block the gated row store.
struct GatedClaimTransaction: StorageTransaction {
    let inner: any StorageTransaction
    let gate: ClaimReadGate
    var rowStore: any RowStore { GatedClaimRowStore(inner: inner.rowStore, gate: gate) }
    var blobStore: any BlobStore { inner.blobStore }
    var auditLog: any AuditLog { inner.auditLog }
}

/// The storage's own handles as a `StorageTransaction` (see
/// `GatedClaimStorage.transaction`).
struct StorageHandles: StorageTransaction {
    let storage: InMemoryStorage
    var rowStore: any RowStore { storage.rowStore }
    var blobStore: any BlobStore { storage.blobStore }
    var auditLog: any AuditLog { storage.auditLog }
}

/// Forwarding storage whose transactions see the gated row store.
struct GatedClaimStorage: Storage {
    let inner: InMemoryStorage
    let gate: ClaimReadGate

    var configuration: EstateConfiguration { inner.configuration }
    var rowStore: any RowStore { inner.rowStore }
    var blobStore: any BlobStore { inner.blobStore }
    var auditLog: any AuditLog { inner.auditLog }
    var observer: any StorageObserver { inner.observer }

    func open(schema: SchemaDeclaration) async throws { try await inner.open(schema: schema) }
    func close() async { await inner.close() }
    func currentSchemaVersion() async throws -> Int { try await inner.currentSchemaVersion() }
    func currentSchemaVersion(for kitID: String) async throws -> Int {
        try await inner.currentSchemaVersion(for: kitID)
    }
    func renameSchemaKit(from oldKitID: String, to newKitID: String) async throws -> SchemaKitRenameOutcome {
        try await inner.renameSchemaKit(from: oldKitID, to: newKitID)
    }
    func migrate(to schema: SchemaDeclaration) async throws { try await inner.migrate(to: schema) }
    /// Runs the block over the storage's own handles, not in an InMemory
    /// transaction. InMemory serializes transaction blocks (another task's block
    /// waits for the open one, PERSISTENCEKIT_SPEC B-2a), so the drainers' claim
    /// reads could never overlap inside real blocks and the gate would wait
    /// forever for drainers queued behind the first. Interleaved blocks are the
    /// case the claim must survive on a backend that does not serialize whole
    /// transactions: the guarded flip gives each row to one session and the
    /// read-back by session returns only what it won.
    func transaction<T: Sendable>(
        isolation: IsolationLevel,
        _ block: @Sendable (any StorageTransaction) async throws -> T
    ) async throws -> T {
        try await block(GatedClaimTransaction(inner: StorageHandles(storage: inner), gate: gate))
    }
}
