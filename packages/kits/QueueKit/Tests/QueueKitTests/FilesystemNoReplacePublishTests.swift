// FilesystemNoReplacePublishTests.swift
//
// Covers the FilesystemBackend's no-replace publish. Every rename that puts a
// file into a maildir slot (new/, claim/, cur/, done/) refuses an existing
// destination: the call throws `QueueError.renameFailed` whose underlying error
// is the POSIX EEXIST, and neither file is replaced. The one exception is the
// B-6 refusal move (an undecodable file retired to done/): on collision the file
// stays where it is and the call does not throw.
//
// Each test seeds the destination by writing its bytes straight into the
// maildir, as a foreign writer would. It then checks the result of the operation
// and that the seeded bytes and the source bytes are both intact.
//
// SPEC: B-1 (write), I-2 (single occupancy), I-3 (two-step claim),
// B-4 (signal-before-move complete), B-6 (refused-file disposal).

import Testing
import Foundation
import SubstrateTypes
@testable import QueueKit

@Suite("Filesystem no-replace publish (QUEUEKIT_SPEC B-1, I-2, I-3, B-4, B-6)")
final class FilesystemNoReplacePublishTests {

    let root: URL

    init() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("queuekit-noreplace-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tmp, withIntermediateDirectories: true)
        root = tmp
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - T1: second write of a colliding file name

    @Test func secondWriteOfSameFileNameThrowsAndKeepsFirst() async throws {
        // suffix "-x-a-b", so they produce one file name. The second write must
        // throw, and new/ must keep the first job's bytes.
        let fs = try makeBackend()
        let first = makeJob(stream: "x", id: "a-b", payload: "first")
        let second = makeJob(stream: "x-a", id: "b", payload: "second")
        let name = WireFormat.filename(for: first)
        #expect(WireFormat.filename(for: second) == name)

        try await fs.write(first)
        let error = await thrownError { try await fs.write(second) }

        #expect(isEExistRenameFailure(error),
                "expected renameFailed(EEXIST), got \(String(describing: error))")
        #expect(entries("new") == [name])
        let stored = job(in: "new", name)
        #expect(stored?.id == first.id)
        #expect(stored?.streamID == first.streamID)
        #expect(stored?.payload == first.payload)
        #expect(entries("tmp").isEmpty)
    }

    // MARK: - T2: second batch write of a colliding file name

    @Test func secondWriteBatchOfSameFileNameThrowsAndKeepsFirst() async throws {
        // As T1, with the second job published through writeBatch. That path
        // has its own publish step (one directory fsync for the batch) and must
        // refuse the same way.
        let fs = try makeBackend()
        let first = makeJob(stream: "x", id: "a-b", payload: "first")
        let second = makeJob(stream: "x-a", id: "b", payload: "second")
        let name = WireFormat.filename(for: first)
        #expect(WireFormat.filename(for: second) == name)

        try await fs.write(first)
        let error = await thrownError { _ = try await fs.writeBatch([second]) }

        #expect(isEExistRenameFailure(error),
                "expected renameFailed(EEXIST), got \(String(describing: error))")
        #expect(entries("new") == [name])
        let stored = job(in: "new", name)
        #expect(stored?.id == first.id)
        #expect(stored?.streamID == first.streamID)
        #expect(stored?.payload == first.payload)
        #expect(entries("tmp").isEmpty)
    }

    // MARK: - T3: duplicate signal through complete

    @Test func duplicateSignalPublishThrowsAndKeepsExistingSignal() async throws {
        // done/ already holds a signal for the job. complete must refuse to
        // replace it, and it must not move the job out of cur/ either.
        let fs = try makeBackend()
        let job = makeJob(stream: "s", id: "j", payload: "p")
        let name = WireFormat.filename(for: job)
        try await fs.write(job)
        let written = try #require(bytes("new", name))
        _ = try await fs.drainAvailable(limit: 10)
        try #require(entries("cur") == [name])
        try seed("done", "j.signal", "occupant")

        let error = await thrownError {
            try await fs.complete(JobID(rawValue: "j"), status: .done, artifacts: [])
        }

        #expect(isEExistRenameFailure(error),
                "expected renameFailed(EEXIST), got \(String(describing: error))")
        #expect(text("done", "j.signal") == "occupant")
        #expect(bytes("cur", name) == written)
        #expect(entries("tmp").contains("j.signal") == false)
    }

    // MARK: - T4: duplicate signal through completeBatch

    @Test func duplicateSignalPublishInCompleteBatchThrowsAndKeepsExistingSignal() async throws {
        // As T3, through completeBatch, which writes its signal without a
        // per-file fsync. It must throw, and the existing signal and the job in
        // cur/ must stay as they were.
        let fs = try makeBackend()
        let job = makeJob(stream: "s", id: "j", payload: "p")
        let name = WireFormat.filename(for: job)
        try await fs.write(job)
        let written = try #require(bytes("new", name))
        _ = try await fs.drainAvailable(limit: 10)
        try #require(entries("cur") == [name])
        try seed("done", "j.signal", "occupant")

        let error = await thrownError {
            _ = try await fs.completeBatch([(jobID: JobID(rawValue: "j"), status: .done)])
        }

        #expect(isEExistRenameFailure(error),
                "expected renameFailed(EEXIST), got \(String(describing: error))")
        #expect(text("done", "j.signal") == "occupant")
        #expect(bytes("cur", name) == written)
        #expect(entries("tmp").contains("j.signal") == false)
    }

    // MARK: - T5: claim onto an occupied cur/ name

    @Test func claimOntoExistingCurFileThrowsAndKeepsBoth() async throws {
        // The second claim rename (claim/ -> cur/) must not replace an occupant
        // of cur/. The claimed file stays in claim/, where a mount-time reclaim
        // finds it (I-3), so the job is not lost.
        let fs = try makeBackend()
        let job = makeJob(stream: "s", id: "c", payload: "p")
        let name = WireFormat.filename(for: job)
        try await fs.write(job)
        let written = try #require(bytes("new", name))
        try seed("cur", name, "occupant")

        let error = await thrownError { _ = try await fs.drainAvailable(limit: 10) }

        #expect(isEExistRenameFailure(error),
                "expected renameFailed(EEXIST), got \(String(describing: error))")
        #expect(text("cur", name) == "occupant")
        let claimed = entries("claim")
        #expect(claimed.count == 1)
        #expect(claimed.first?.hasSuffix("-\(name)") == true)
        let claimedName = claimed.first
        #expect(claimedName.flatMap { bytes("claim", $0) } == written)
    }

    // MARK: - T6: complete onto an occupied done/ name

    @Test func completeOntoExistingDoneFileThrowsAndKeepsBoth() async throws {
        // The job move (cur/ -> done/) must not replace an occupant of done/.
        // The signal published before that refused move must be withdrawn so
        // a retry is not blocked by its own signal.
        let fs = try makeBackend()
        let job = makeJob(stream: "s", id: "d", payload: "p")
        let name = WireFormat.filename(for: job)
        try await fs.write(job)
        let written = try #require(bytes("new", name))
        _ = try await fs.drainAvailable(limit: 10)
        try #require(entries("cur") == [name])
        try seed("done", name, "occupant")

        let error = await thrownError {
            try await fs.complete(JobID(rawValue: "d"), status: .done, artifacts: [])
        }

        #expect(isEExistRenameFailure(error),
                "expected renameFailed(EEXIST), got \(String(describing: error))")
        #expect(text("done", name) == "occupant")
        #expect(bytes("cur", name) == written)
        #expect(entries("done").contains("\(job.id.rawValue).signal") == false)
    }

    // MARK: - T7: reclaim onto an occupied new/ name

    @Test func reclaimOntoExistingNewFileThrowsAndKeepsBoth() async throws {
        // reclaimInFlight moves cur/ back to new/. An occupant of new/ must not
        // be replaced: the reclaim throws, and the job stays in cur/.
        let fs = try makeBackend()
        let job = makeJob(stream: "s", id: "r", payload: "p")
        let name = WireFormat.filename(for: job)
        try await fs.write(job)
        let written = try #require(bytes("new", name))
        _ = try await fs.drainAvailable(limit: 10)
        try #require(entries("cur") == [name])
        try seed("new", name, "occupant")

        let error = await thrownError { _ = try await fs.reclaimInFlight() }

        #expect(isEExistRenameFailure(error),
                "expected renameFailed(EEXIST), got \(String(describing: error))")
        #expect(text("new", name) == "occupant")
        #expect(bytes("cur", name) == written)
    }

    // MARK: - T8: B-6 refusal move onto an occupied done/ name

    @Test func refusedFileOntoExistingDoneFileStaysWithoutThrowing() async throws {
        // An undecodable claimed file is retired to done/ under B-6. When done/
        // already holds that name, the refusal move must leave the file in cur/
        // and must not throw. The occupant of done/ must stay as it was.
        let fs = try makeBackend()
        // The name a valid job would have. No such job is written; only the name is used.
        let name = WireFormat.filename(for: makeJob(stream: "s", id: "bad", payload: "p"))
        try seed("new", name, "not json")
        try seed("done", name, "occupant")

        var claimed = 0
        let error = await thrownError {
            claimed = try await fs.drainAvailable(limit: 10).count
        }

        #expect(error == nil, "expected no throw, got \(String(describing: error))")
        #expect(claimed == 0)
        #expect(text("done", name) == "occupant")
        #expect(text("cur", name) == "not json")
    }

    // MARK: - T9: stream-scoped B-6 refusal onto an occupied done/ name

    @Test func streamRefusedFileOntoExistingDoneFileStaysInNewWithoutThrowing() async throws {
        // Stream-scoped drains decode before claiming, so a refused move leaves
        // the undecodable file in new/, not cur/.
        let fs = try makeBackend()
        let name = WireFormat.filename(for: makeJob(stream: "s", id: "bad", payload: "p"))
        try seed("new", name, "not json")
        try seed("done", name, "occupant")

        var claimed = 0
        let error = await thrownError {
            claimed = try await fs.drainAvailable(stream: StreamID(rawValue: "s"), limit: 10).count
        }

        #expect(error == nil, "expected no throw, got \(String(describing: error))")
        #expect(claimed == 0)
        #expect(text("done", name) == "occupant")
        #expect(text("new", name) == "not json")
    }

    // MARK: - T10: batch completion withdraws its signal after a refused job move

    @Test func completeBatchOntoExistingDoneFileThrowsAndWithdrawsSignal() async throws {
        let fs = try makeBackend()
        let job = makeJob(stream: "s", id: "d", payload: "p")
        let name = WireFormat.filename(for: job)
        try await fs.write(job)
        let written = try #require(bytes("new", name))
        _ = try await fs.drainAvailable(limit: 10)
        try #require(entries("cur") == [name])
        try seed("done", name, "occupant")

        let error = await thrownError {
            _ = try await fs.completeBatch([(jobID: job.id, status: .done)])
        }

        #expect(isEExistRenameFailure(error),
                "expected renameFailed(EEXIST), got \(String(describing: error))")
        #expect(text("done", name) == "occupant")
        #expect(bytes("cur", name) == written)
        #expect(entries("done").contains("\(job.id.rawValue).signal") == false)
    }

    // MARK: - helpers

    /// A backend over this test's temp root, node 1 as in the other suites.
    private func makeBackend() throws -> FilesystemBackend {
        try FilesystemBackend(root: root, hlcGenerator: HLCGenerator(nodeID: 1))
    }

    /// A job whose submittedAt HLC has physical time 1, logical 0, node 1. The
    /// HLC is the file-name prefix, so the file name is fixed by the job's fields.
    private func makeJob(stream: String, id: String, payload: String) -> Job {
        Job(
            id: JobID(rawValue: id),
            streamID: StreamID(rawValue: stream),
            submittedAt: HLC(physicalTime: 1, logicalCount: 0, nodeID: 1),
            priority: 50,
            payload: Data(payload.utf8),
            extensions: [:])
    }

    /// The bytes of one maildir entry, or nil when it does not exist.
    private func bytes(_ sub: String, _ name: String) -> Data? {
        FileManager.default.contents(
            atPath: root.appendingPathComponent(sub).appendingPathComponent(name).path)
    }

    /// The text of one maildir entry, or nil when it does not exist.
    private func text(_ sub: String, _ name: String) -> String? {
        bytes(sub, name).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Plants `contents` as a maildir entry, as a foreign writer would.
    private func seed(_ sub: String, _ name: String, _ contents: String) throws {
        try Data(contents.utf8).write(
            to: root.appendingPathComponent(sub).appendingPathComponent(name))
    }

    /// The sorted entry names in one maildir subdirectory.
    private func entries(_ sub: String) -> [String] {
        let dir = root.appendingPathComponent(sub).path
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.sorted()
    }

    /// The job a maildir entry holds, or nil when the entry is missing or does not decode.
    private func job(in sub: String, _ name: String) -> Job? {
        guard let data = bytes(sub, name) else { return nil }
        return try? WireFormat.decoder.decode(Job.self, from: data)
    }

    /// Runs `body` and returns the error it throws, or nil when it returns.
    /// Returning the error, rather than failing inside, lets each expectation
    /// after the call run and report on its own.
    private func thrownError<T>(_ body: () async throws -> T) async -> (any Error)? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error
        }
    }

    /// True when `error` is `QueueError.renameFailed` whose underlying error is
    /// the POSIX EEXIST from the NSPOSIXErrorDomain, the code a no-replace publish returns.
    private func isEExistRenameFailure(_ error: (any Error)?) -> Bool {
        guard let queueError = error as? QueueError,
              case .renameFailed(from: _, to: _, underlying: let underlying) = queueError
        else { return false }
        let posix = underlying as NSError
        return posix.domain == NSPOSIXErrorDomain
            && posix.code == Int(POSIXErrorCode.EEXIST.rawValue)
    }
}
