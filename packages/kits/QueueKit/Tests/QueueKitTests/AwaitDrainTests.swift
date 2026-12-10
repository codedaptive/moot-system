// AwaitDrainTests.swift
//
// Covers the await-empty latch: `QueueKit.awaitDrain(...)` blocks until both
// maildir frontiers
// (pending `new/` plus `claim/` mid-claim, and in-flight `cur/`) are clear, returns promptly on an
// already-empty queue, and times out rather than hanging when work never
// completes.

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
@testable import QueueKit

@Suite("awaitDrain await-empty latch (QUEUEKIT_SPEC B-5, I-2)")
final class AwaitDrainTests {

    let root: URL

    init() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("queuekit-awaitdrain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tmp, withIntermediateDirectories: true)
        root = tmp
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeKit() throws -> QueueKit {
        try QueueKit(root: root, hlcGenerator: HLCGenerator(nodeID: 1))
    }

    private func makeJob(_ tag: String) -> Job {
        makeJob(stream: "encode", tag)
    }

    private func makeJob(stream: String, _ tag: String) -> Job {
        Job(
            id: JobID.generate(),
            streamID: StreamID(rawValue: stream),
            submittedAt: HLC(physicalTime: 1, logicalCount: 0, nodeID: 1),
            priority: 50,
            payload: Data(tag.utf8))
    }

    // MARK: - Returns promptly on an already-empty queue

    @Test func awaitDrainReturnsPromptlyWhenAlreadyEmpty() async throws {
        let kit = try makeKit()
        // Nothing sent — both frontiers are already clear. The first poll
        // must see zero/zero and return without sleeping or timing out.
        let start = ContinuousClock.now
        try await kit.awaitDrain()
        let elapsed = ContinuousClock.now - start
        // Far below the 20 ms poll interval: it returned on the first probe.
        #expect(elapsed < .milliseconds(15))
    }

    // MARK: - Releases only after the last job is drained AND replied

    @Test func awaitDrainReleasesAfterFullProcessing() async throws {
        let kit = try makeKit()
        try await kit.send(makeJob("a"))
        try await kit.send(makeJob("b"))

        // A concurrent "worker": drain both, then reply terminal for each so
        // they move new/ → cur/ → done/. awaitDrain must not release until
        // both replies have landed.
        let worker = Task {
            // Small stagger so awaitDrain observes a non-empty frontier first.
            try await Task.sleep(for: .milliseconds(30))
            let batch = try await kit.drain(limit: 100_000)
            for pair in batch {
                try await kit.reply(
                    to: pair.job.id, status: .done, artifacts: [])
            }
        }

        try await kit.awaitDrain()
        try await worker.value

        // Post-condition: both frontiers empty.
        #expect(try await kit.inFlight().isEmpty)
        let pending = try await kit.backend.pendingCount()
        #expect(pending == 0)
        // Both jobs landed in done/.
        #expect(try await kit.completed().count == 2)
    }

    // MARK: - Does NOT release while a job is claimed but not replied

    @Test func awaitDrainBlocksWhileInFlight() async throws {
        let kit = try makeKit()
        try await kit.send(makeJob("a"))
        // Claim the job (new/ → cur/) but never reply — it stays in-flight.
        _ = try await kit.drain(limit: 100_000)
        #expect(try await kit.inFlight().count == 1)

        // awaitDrain with a short timeout must throw drainTimeout, proving it
        // treats an unreplied in-flight job as "not yet drained" and does not
        // release early.
        await #expect(throws: QueueError.self) {
            try await kit.awaitDrain(
                pollInterval: .milliseconds(10), timeout: .milliseconds(120))
        }
    }

    // MARK: - Stream-scoped barrier ignores other streams

    // On a SHARED queue carrying more than one stream, awaitDrain(stream:) must
    // streams' pending jobs (e.g. dreaming enqueued on recall) that a
    // stream-scoped drainer never processes. The GLOBAL awaitDrain waits on
    // them and throws drainTimeout.
    @Test func awaitDrainStreamIgnoresOtherStreams() async throws {
        let kit = try makeKit()
        // One encode job + two dreaming jobs on the same (shared) queue.
        try await kit.send(makeJob(stream: "encode", "e"))
        try await kit.send(makeJob(stream: "dreaming", "d1"))
        try await kit.send(makeJob(stream: "dreaming", "d2"))

        // Drain + reply ONLY the encode stream.
        let batch = try await kit.drain(stream: StreamID(rawValue: "encode"), limit: 100_000)
        #expect(batch.count == 1)
        for pair in batch {
            try await kit.reply(to: pair.job.id, status: .done, artifacts: [])
        }

        // stream-scoped barrier must release promptly anyway.
        let start = ContinuousClock.now
        try await kit.awaitDrain(
            stream: StreamID(rawValue: "encode"),
            pollInterval: .milliseconds(20), timeout: .seconds(5))
        #expect((ContinuousClock.now - start) < .seconds(1))

        // Contrast: the GLOBAL barrier times out, because the dreaming jobs
        // are still pending; the stream-scoped barrier above does not wait on them.
        await #expect(throws: QueueError.self) {
            try await kit.awaitDrain(
                pollInterval: .milliseconds(10), timeout: .milliseconds(120))
        }
    }

    // MARK: - Times out rather than hanging when pending never clears

    @Test func awaitDrainTimesOutOnStuckPending() async throws {
        let kit = try makeKit()
        try await kit.send(makeJob("a"))
        // No worker drains it — the job sits in new/ forever. awaitDrain must
        // surface a bounded drainTimeout, never hang.
        var threwTimeout = false
        do {
            try await kit.awaitDrain(
                pollInterval: .milliseconds(10), timeout: .milliseconds(100))
        } catch QueueError.drainTimeout(let pending, let inFlight) {
            threwTimeout = true
            #expect(pending == 1)
            #expect(inFlight == 0)
        }
        #expect(threwTimeout)
    }

    // MARK: - Progress resets the no-progress deadline

    // A slow-but-progressing drain must NOT time out even when the TOTAL wait
    // exceeds `timeout`: the deadline resets each time the outstanding count
    // (pending + in-flight) drops below its lowest observed value. A wall-clock
    // cap would false-time-out a drain whose CPU-starved workers are still progressing.
    @Test func awaitDrainProgressResetsDeadline() async throws {
        let kit = try makeKit()
        for tag in ["a", "b", "c", "d"] { try await kit.send(makeJob(tag)) }

        // Worker: claim all four up front (pending → in-flight), then reply
        // one every 600 ms. Total drain ≈ 2.4 s, beyond the 2 s timeout,
        // but every completion lands well inside a fresh 2 s window.
        let worker = Task {
            let batch = try await kit.drain(limit: 100_000)
            for pair in batch {
                try await Task.sleep(for: .milliseconds(600))
                try await kit.reply(
                    to: pair.job.id, status: .done, artifacts: [])
            }
        }

        // A wall-clock cap would throw at 2 s with jobs still in flight;
        // the progress-based deadline must ride the resets to completion.
        try await kit.awaitDrain(
            pollInterval: .milliseconds(10), timeout: .seconds(2))
        try await worker.value
        #expect(try await kit.completed().count == 4)
    }

    // Partial progress then a stall must STILL time out: replying one of three
    // jobs resets the deadline once, but the remaining two never move, so the
    // no-progress deadline fires. Proves progress-based ≠ never-times-out.
    @Test func awaitDrainTimesOutWhenProgressStalls() async throws {
        let kit = try makeKit()
        for tag in ["a", "b", "c"] { try await kit.send(makeJob(tag)) }
        // Claim all three (new/ → cur/), reply exactly ONE, then stall.
        let batch = try await kit.drain(limit: 100_000)
        try await kit.reply(to: batch[0].job.id, status: .done, artifacts: [])

        var threwTimeout = false
        do {
            try await kit.awaitDrain(
                pollInterval: .milliseconds(10), timeout: .milliseconds(150))
        } catch QueueError.drainTimeout(let pending, let inFlight) {
            threwTimeout = true
            #expect(pending == 0)
            #expect(inFlight == 2)
        }
        #expect(threwTimeout)
    }

    // MARK: - A job between the two claim renames is still outstanding

    /// Move the one file in `new/` into `claim/` under a claim-attempt name,
    /// the state `claimEntry` leaves a job in between its two renames.
    private func holdInClaim() throws {
        let fm = FileManager.default
        let newDir = root.appendingPathComponent("new")
        let entry = try #require(try fm.contentsOfDirectory(atPath: newDir.path).first)
        let claimDir = root.appendingPathComponent("claim")
        try fm.createDirectory(at: claimDir, withIntermediateDirectories: true)
        try fm.moveItem(at: newDir.appendingPathComponent(entry),
                        to: claimDir.appendingPathComponent(String(repeating: "0", count: 32) + "-" + entry))
    }

    // A job in `claim/` sits outside both `new/` and `cur/`. The pending
    // frontier counts it, so a drain wait never reads the transit as a job
    // finishing (no false progress, no early release).
    @Test func awaitDrainCountsAJobHeldInClaim() async throws {
        let kit = try makeKit()
        try await kit.send(makeJob("a"))
        try holdInClaim()
        #expect(try await kit.pendingCount() == 1, "a job in claim/ is pending")
        #expect(try await kit.pendingCount(stream: StreamID(rawValue: "encode")) == 1)
        #expect(try await kit.pendingCount(stream: StreamID(rawValue: "other")) == 0)
        var threwTimeout = false
        do {
            try await kit.awaitDrain(
                pollInterval: .milliseconds(5), timeout: .milliseconds(50))
        } catch QueueError.drainTimeout(let pending, let inFlight) {
            threwTimeout = true
            #expect(pending == 1)
            #expect(inFlight == 0)
        }
        #expect(threwTimeout, "a job held in claim/ must keep the wait open")
    }

    // An unreadable frontier is a read failure, never a zero: the depth probe
    // throws `backendUnavailable` (SPEC: a failed `pendingCount` read is not
    // reported as depth 0), so a drain wait cannot release on an under-count.
    @Test func pendingCountFailsOnAnUnreadableClaimDirectory() async throws {
        let kit = try makeKit()
        let claimDir = root.appendingPathComponent("claim")
        let fm = FileManager.default
        try fm.createDirectory(at: claimDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: claimDir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claimDir.path) }
        await #expect { _ = try await kit.pendingCount() } throws: { Self.isBackendUnavailable($0) }
        await #expect {
            _ = try await kit.pendingCount(stream: StreamID(rawValue: "encode"))
        } throws: { Self.isBackendUnavailable($0) }
    }

    private static func isBackendUnavailable(_ error: any Error) -> Bool {
        if case QueueError.backendUnavailable = error { return true }
        return false
    }

    // Every maildir directory is created at open; a frontier directory removed
    // afterwards reads as empty, never as an error.
    @Test func pendingCountReadsAMissingClaimDirectoryAsZero() async throws {
        let kit = try makeKit()
        try await kit.send(makeJob("a"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("claim"))
        #expect(try await kit.pendingCount() == 1)
        #expect(try await kit.pendingCount(stream: StreamID(rawValue: "encode")) == 1)
    }
}
