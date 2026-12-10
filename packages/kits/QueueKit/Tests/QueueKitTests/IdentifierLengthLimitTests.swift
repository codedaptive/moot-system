// IdentifierLengthLimitTests.swift
//
// job id together longer than `QueueIdentifier.maxClaimIdentifierUTF8Bytes`
// (177) UTF-8 bytes are refused at write, by every backend, before any storage
// `QueueIdentifier.maxStreamIDUTF8Bytes` (176). The bound is what the
// Filesystem backend's claim name, at the widest HLC the type allows, leaves
// under NAME_MAX, so a job the drain or the lease cannot name never enters the
// queue.

import Testing
import Foundation
import SubstrateTypes
import PersistenceKit
import PersistenceKitInMemory
@testable import QueueKit

@Suite("Identifier length limit (QUEUEKIT_SPEC § 6)")
final class IdentifierLengthLimitTests {

    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("queuekit-idlimit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private func makeFilesystem() throws -> FilesystemBackend {
        try FilesystemBackend(root: root.appendingPathComponent("maildir"),
                              hlcGenerator: HLCGenerator(nodeID: 1))
    }

    private func makePersistence() async throws -> PersistenceKitBackend {
        let storage = InMemoryStorage(
            configuration: EstateConfiguration(estateID: UUID(), backend: .inMemory))
        try await PersistenceKitBackend.openSchema(on: storage)
        return PersistenceKitBackend(storage: storage)
    }

    /// The widest HLC the field types allow: `%016lld` of `Int64.min` is 20
    /// characters, `%08d` of `Int32.min` is 11, and the node id renders
    /// unsigned at 10, so the sortable HLC is 43 characters, not the 36 a
    /// clock value renders at.
    private static let widestHLC = HLC(physicalTime: .min, logicalCount: .min, nodeID: -1)

    private func job(stream: String, id: String = JobID.generate().rawValue,
                     at hlc: HLC = HLC(physicalTime: 1, logicalCount: 0, nodeID: 1)) -> Job {
        Job(id: JobID(rawValue: id), streamID: StreamID(rawValue: stream),
            submittedAt: hlc, priority: 50, payload: Data("p".utf8), extensions: [:])
    }

    private func isInvalidIdentifier(_ error: any Error) -> Bool {
        if case QueueError.invalidIdentifier = error { return true }
        return false
    }

    private static let combined = QueueIdentifier.maxClaimIdentifierUTF8Bytes

    /// job id.
    private var overLimitStream: String {
        String(repeating: "s", count: QueueIdentifier.maxStreamIDUTF8Bytes + 1)
    }

    /// combined bound.
    private var overLimitJobID: String { String(repeating: "j", count: Self.combined - 6 + 1) }

    // MARK: - The limit itself

    /// 177 is what the claim name `claim/<32 hex>-<HLC>-<stream>-<job id>`
    /// leaves of NAME_MAX (255) at the widest HLC; the lease temp name of the
    @Test func boundIsTheClaimNameBudget() {
        #expect(Self.combined == 177)
        #expect(QueueIdentifier.maxStreamIDUTF8Bytes == 176)
        let hlc = WireFormat.sortableHLC(Self.widestHLC).utf8.count
        #expect(hlc == 43)
        #expect(FilesystemBackend.claimPrefixLength + hlc + 2 + Self.combined == 255)
        // `.<stream>.drain.lease.tmp.pid-<10-digit pid>-<36-char UUID>`.
        let leaseTemp = 1 + QueueIdentifier.maxStreamIDUTF8Bytes + ".drain.lease.tmp.".utf8.count
            + "pid-".utf8.count + 10 + 1 + 36
        #expect(leaseTemp == 245)
        #expect(leaseTemp <= 255)
    }

    // MARK: - GeniusLocusKit's lane centroid checkpoint id

    /// GeniusLocusKit keys a lane centroid checkpoint `"lane:"` plus a
    /// is accepted at `write` and `writeBatch` by every backend, and the
    /// Filesystem backend drains it at the widest HLC.
    @Test func centroidCheckpointJobIDIsAcceptedOnEveryBackend() async throws {
        let stream = "p05-container-centroids"
        let first = "lane:" + String(repeating: "0123456789abcdef", count: 4)
        let second = "lane:" + String(repeating: "fedcba9876543210", count: 4)
        #expect(first.utf8.count == 69)

        let fs = try makeFilesystem()
        try await fs.write(job(stream: stream, id: first, at: Self.widestHLC))
        #expect(try await fs.writeBatch([job(stream: stream, id: second, at: Self.widestHLC)]) == 1)
        let fsDrained = try await fs.drainAvailable(stream: StreamID(rawValue: stream), limit: 10)
        #expect(Set(fsDrained.map(\.job.id.rawValue)) == [first, second])
        #expect(try await fs.pendingCount() == 0)

        let pk = try await makePersistence()
        try await pk.write(job(stream: stream, id: first))
        #expect(try await pk.writeBatch([job(stream: stream, id: second)]) == 1)
        let pkDrained = try await pk.drainAvailable(stream: StreamID(rawValue: stream), limit: 10)
        #expect(Set(pkDrained.map(\.job.id.rawValue)) == [first, second])
    }

    // MARK: - Filesystem backend

    @Test func filesystemWriteRefusesStreamOverLimit() async throws {
        let fs = try makeFilesystem()
        do {
            try await fs.write(job(stream: overLimitStream))
            Issue.record("an over-limit stream was accepted")
        } catch { #expect(isInvalidIdentifier(error)) }
        #expect(try await fs.pendingCount() == 0)
    }

    /// The bound counts UTF-8 bytes, not characters: 88 two-byte scalars and a
    /// 2-byte job id are 178 bytes and are refused although they are only 90
    /// characters.
    @Test func filesystemWriteCountsUTF8Bytes() async throws {
        let fs = try makeFilesystem()
        let wide = String(repeating: "\u{00E9}", count: 88)
        do {
            try await fs.write(job(stream: wide, id: "jj"))
            Issue.record("a 178-byte stream and job id were accepted")
        } catch { #expect(isInvalidIdentifier(error)) }
        #expect(try await fs.pendingCount() == 0)
    }

    @Test func filesystemWriteRefusesJobIDOverLimit() async throws {
        let fs = try makeFilesystem()
        do {
            try await fs.write(job(stream: "encode", id: overLimitJobID))
            Issue.record("an over-limit job id was accepted")
        } catch { #expect(isInvalidIdentifier(error)) }
        #expect(try await fs.pendingCount() == 0)
    }

    /// A batch with one over-limit job writes nothing: every job is checked
    /// before the first file is created.
    @Test func filesystemWriteBatchRefusesBeforeAnyFile() async throws {
        let fs = try makeFilesystem()
        do {
            _ = try await fs.writeBatch([job(stream: "encode"), job(stream: overLimitStream)])
            Issue.record("a batch holding an over-limit stream was accepted")
        } catch { #expect(isInvalidIdentifier(error)) }
        #expect(try await fs.pendingCount() == 0)
    }

    /// S + J = 178 at the widest HLC is refused at `write` and `writeBatch`.
    @Test func filesystemRefusesOneByteOverTheBound() async throws {
        let fs = try makeFilesystem()
        let over = job(stream: String(repeating: "s", count: 89),
                       id: String(repeating: "a", count: 89), at: Self.widestHLC)
        do {
            try await fs.write(over)
            Issue.record("S + J = 178 was accepted by write")
        } catch { #expect(isInvalidIdentifier(error)) }
        do {
            _ = try await fs.writeBatch([over])
            Issue.record("S + J = 178 was accepted by writeBatch")
        } catch { #expect(isInvalidIdentifier(error)) }
        #expect(try await fs.pendingCount() == 0)
    }

    /// S + J = 177, stamped with the widest HLC, writes and then drains
    /// through both claim paths: the claim name is exactly 255 bytes, NAME_MAX.
    @Test func filesystemAtTheBoundWritesAndDrains() async throws {
        let fs = try makeFilesystem()
        let stream = String(repeating: "s", count: 89)
        let first = job(stream: stream, id: String(repeating: "a", count: 88), at: Self.widestHLC)
        let second = job(stream: stream, id: String(repeating: "b", count: 88), at: Self.widestHLC)
        #expect(stream.utf8.count + first.id.rawValue.utf8.count == Self.combined)
        try await fs.write(first)
        #expect(try await fs.writeBatch([second]) == 1)
        let all = try await fs.drainAvailable(limit: 1)
        #expect(all.map(\.job.id) == [first.id])
        let scoped = try await fs.drainAvailable(stream: StreamID(rawValue: stream), limit: 10)
        #expect(scoped.map(\.job.id) == [second.id])
        #expect(try await fs.pendingCount() == 0)
    }

    // MARK: - PersistenceKit backend

    /// through `write` and `writeBatch`. Nothing is stored.
    @Test func persistenceKitRefusesEveryInvalidIdentifierClass() async throws {
        let pk = try await makePersistence()
        let invalid = ["", ".", "..", "a/b", "a\\b", "a\u{0}b", "a\u{1F}b", "a\u{7F}b"]
        for bad in invalid {
            for candidate in [job(stream: bad), job(stream: "encode", id: bad)] {
                do {
                    try await pk.write(candidate)
                    Issue.record("write accepted \(candidate.streamID.rawValue.debugDescription) / \(candidate.id.rawValue.debugDescription)")
                } catch { #expect(isInvalidIdentifier(error)) }
                do {
                    _ = try await pk.writeBatch([job(stream: "encode"), candidate])
                    Issue.record("writeBatch accepted \(candidate.streamID.rawValue.debugDescription) / \(candidate.id.rawValue.debugDescription)")
                } catch { #expect(isInvalidIdentifier(error)) }
            }
        }
        #expect(try await pk.pendingCount() == 0)
    }

    /// PersistenceKit builds no file name from an id but applies the same
    /// combined bound, so a job is valid on every backend or on none.
    @Test func persistenceKitRefusesOverLimitStreamAndJobID() async throws {
        let pk = try await makePersistence()
        let combinedOver = job(stream: String(repeating: "s", count: 89), id: String(repeating: "a", count: 89))
        for candidate in [job(stream: overLimitStream), job(stream: "encode", id: overLimitJobID), combinedOver] {
            do {
                try await pk.write(candidate)
                Issue.record("write accepted an over-limit identifier")
            } catch { #expect(isInvalidIdentifier(error)) }
            do {
                _ = try await pk.writeBatch([job(stream: "encode"), candidate])
                Issue.record("writeBatch accepted an over-limit identifier")
            } catch { #expect(isInvalidIdentifier(error)) }
        }
        #expect(try await pk.pendingCount() == 0)
    }

    @Test func persistenceKitAtTheBoundWritesAndDrains() async throws {
        let pk = try await makePersistence()
        let stream = String(repeating: "s", count: 89)
        let atLimit = job(stream: stream, id: String(repeating: "a", count: 88))
        try await pk.write(atLimit)
        let drained = try await pk.drainAvailable(stream: StreamID(rawValue: stream), limit: 10)
        #expect(drained.map(\.job.id) == [atLimit.id])
    }

    // MARK: - Drain lease

    /// A SQLite estate's lease file lives beside its database. Over
    /// `maxStreamIDUTF8Bytes` (a 177-byte stream), `acquireDrainLease` throws
    /// `invalidIdentifier`; it does not return nil, which callers read as
    /// "another drainer holds it".
    @Test func drainLeaseRefusesOverLimitStreamWithAnError() async throws {
        let store = try await sqliteConfiguredCheckpoints()
        do {
            _ = try store.acquireDrainLease(stream: StreamID(rawValue: overLimitStream))
            Issue.record("acquireDrainLease did not refuse an over-limit stream")
        } catch { #expect(isInvalidIdentifier(error)) }
        do {
            _ = try store.acquireDrainLease(stream: StreamID(rawValue: "a/b"))
            Issue.record("acquireDrainLease did not refuse a path separator")
        } catch { #expect(isInvalidIdentifier(error)) }
    }

    /// A 176-byte stream, the longest a write can carry, takes the lease.
    @Test func drainLeaseAcquiresAStreamAtTheLimit() async throws {
        let store = try await sqliteConfiguredCheckpoints()
        let stream = StreamID(rawValue: String(repeating: "s", count: QueueIdentifier.maxStreamIDUTF8Bytes))
        let lease = try store.acquireDrainLease(stream: stream)
        #expect(lease != nil)
        let leaseFile = root.appendingPathComponent("\(stream.rawValue).drain.lease")
        #expect(FileManager.default.fileExists(atPath: leaseFile.path))
    }

    /// A checkpoint store whose storage reports a SQLite configuration at
    /// `root/queue.sqlite`, so `acquireDrainLease` takes the lease-file path.
    /// The rows live in memory; only the configuration is SQLite's.
    private func sqliteConfiguredCheckpoints() async throws -> QueueCheckpointStore {
        let inner = InMemoryStorage(
            configuration: EstateConfiguration(estateID: UUID(), backend: .inMemory))
        let storage = SQLiteConfiguredStorage(
            inner: inner,
            configuration: EstateConfiguration(
                estateID: UUID(), backend: .sqlite(url: root.appendingPathComponent("queue.sqlite"))))
        try await PersistenceKitBackend.openSchema(on: storage)
        return try QueueCheckpointStore(queue: QueueKit(backend: PersistenceKitBackend(storage: storage)))
    }
}

/// Forwarding storage that reports a caller-chosen configuration. Lets a test
/// reach the SQLite lease path without a SQLite storage product.
private struct SQLiteConfiguredStorage: Storage {
    let inner: InMemoryStorage
    let configuration: EstateConfiguration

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
    func transaction<T: Sendable>(
        isolation: IsolationLevel,
        _ block: @Sendable (any StorageTransaction) async throws -> T
    ) async throws -> T {
        try await inner.transaction(isolation: isolation, block)
    }
}
