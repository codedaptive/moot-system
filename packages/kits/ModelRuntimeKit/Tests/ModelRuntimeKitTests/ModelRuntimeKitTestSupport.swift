// The shared setup of this folder's tests (one setup file for the folder, by the small-files rule for test setup;
// past 150 lines because it holds the fakes and fixtures of four test files, most of them used by two or more).
import CryptoKit
import Foundation
import Testing
@testable import ModelRuntimeKit

func reserve(_ owner: String, package: String, bytes: Int64,
                     priority: RuntimePriority = .foreground) -> RuntimeReserveRequest {
    RuntimeReserveRequest(ownerID: owner, packageID: package, priority: priority,
        requestBytes: bytes, deadline: Date(timeIntervalSinceNow: 60))
}

struct PackageFiles {
    let directory: URL
    let tokenizer: Data = Data("p08 tokenizer fixture".utf8)
    let weights: Data = Data("p08 immutable weights fixture".utf8)
    let tokenizerURL: URL
    let weightsURL: URL
    var tokenizerAsset: ModelAsset { ModelAsset(name: "tokenizer.bin", path: tokenizerURL.path,
        sha256: Self.hash(tokenizer), bytes: Int64(tokenizer.count)) }

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("p08-runtime-\(UUID())", isDirectory: true)
        tokenizerURL = directory.appendingPathComponent("tokenizer.bin")
        weightsURL = directory.appendingPathComponent("weights.bin")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try tokenizer.write(to: tokenizerURL)
        try weights.write(to: weightsURL)
    }

    func descriptor() throws -> ModelPackageDescriptor {
        try descriptor(pathsUnder: directory.path)
    }

    /// The fixture's descriptor under its own revision: a distinct package
    /// over the same files.
    func descriptor(revision: String) throws -> ModelPackageDescriptor {
        try descriptor(pathsUnder: directory.path, revision: revision)
    }

    /// The fixture's descriptor under its own revision and task kinds: a distinct package over the
    /// same files, for a test that needs a package serving a task kind the default does not.
    func descriptor(revision: String, taskKinds: Set<String>) throws -> ModelPackageDescriptor {
        try descriptor(pathsUnder: directory.path, revision: revision, taskKinds: taskKinds)
    }

    func descriptor(pathsUnder root: String, revision: String = "fixture-r1",
                    taskKinds: Set<String> = ["classification"]) throws -> ModelPackageDescriptor {
        let assets = [tokenizerAsset, ModelAsset(name: "weights.bin", path: weightsURL.path,
            sha256: Self.hash(weights), bytes: Int64(weights.count))]
        let locatedAssets = assets.map { asset in
            ModelAsset(name: asset.name, path: URL(fileURLWithPath: root).appendingPathComponent(asset.name).path,
                sha256: asset.sha256, bytes: asset.bytes)
        }
        let provisional = ModelPackageDescriptor(packageID: "", checkpointRevision: revision, assets: locatedAssets,
            tokenizerHash: tokenizerAsset.sha256, architecture: "fixture-classifier", precision: "fp32",
            backendABI: "p08-test-v1", adapterVersion: "1", supportedTaskKinds: taskKinds,
            languages: ["en"], inputLimit: 4096, outputLimit: 64,
            installedBytes: Int64(tokenizer.count + weights.count), estimatedPeakBytes: 100)
        return ModelPackageDescriptor(packageID: try provisional.derivedPackageID(),
            checkpointRevision: provisional.checkpointRevision, assets: provisional.assets,
            tokenizerHash: provisional.tokenizerHash, architecture: provisional.architecture,
            precision: provisional.precision, backendABI: provisional.backendABI,
            adapterVersion: provisional.adapterVersion, supportedTaskKinds: provisional.supportedTaskKinds,
            languages: provisional.languages, inputLimit: provisional.inputLimit,
            outputLimit: provisional.outputLimit, installedBytes: provisional.installedBytes,
            estimatedPeakBytes: provisional.estimatedPeakBytes)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

func expectLoadFailure(_ failure: any Error, expected: RuntimeFailure) async throws {
    struct Refusing: ModelRuntimeBackendFactory {
        let failure: any Error
        func load(descriptor: ModelPackageDescriptor) async throws -> any ModelRuntimeBackend { throw failure }
    }
    let files = try PackageFiles()
    defer { files.remove() }
    let descriptor = try files.descriptor()
    let manager = ModelRuntimeManager(limitBytes: 1 << 30, hostPolicy: .worker, factory: Refusing(failure: failure))
    try await manager.register(descriptor: descriptor)
    let lease = try await manager.reserve(request: reserve("load-failure", package: descriptor.packageID, bytes: 0))
    await #expect(throws: expected) { _ = try await manager.session(packageID: descriptor.packageID, reservation: lease) }
    await manager.release(reservation: lease)
}

actor RefusingRunFactory: ModelRuntimeBackendFactory {
    private let backend: RefusingRunBackend
    private var loads = 0

    init(backend: RefusingRunBackend = RefusingRunBackend(packageID: "fixture")) { self.backend = backend }
    func load(descriptor: ModelPackageDescriptor) async throws -> any ModelRuntimeBackend {
        loads += 1
        return backend
    }
    func loadCount() -> Int { loads }
}

struct RefusingSpanEncoder: HostedSpanEncoder {
    func encode(_ texts: [String], as kind: HostedTextKind) async throws -> [[Float]] {
        throw ModelEngineRefusal(model: "k", reason: "refused on run")
    }
    func hostedPlacement() async -> HostedPlacement? { HostedPlacement(unit: .neuralEngine) }
}

struct RefusingPairScorer: HostedPairScorer {
    func score(query: String, passages: [String]) async throws -> [Float] {
        throw ModelEngineRefusal(model: "k", reason: "refused on run")
    }
    func hostedPlacement() async -> HostedPlacement? { HostedPlacement(unit: .neuralEngine) }
}

actor RefusalGate {
    private var opened = false
    private var entered = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        entered = true
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func didEnter() -> Bool { entered }
    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

func waitForRefusalState(_ predicate: () async -> Bool) async -> Bool {
    for _ in 0..<20_000 {
        if await predicate() { return true }
        await Task.yield()
    }
    return false
}

func refusalClassification() -> ClassificationRequest {
    ClassificationRequest(requestID: UUID(), text: "x", labels: [RuntimeLabel(id: "a", text: "A")],
        multiLabel: false, taskRecipe: "fixture", limit: 1, deadline: Date(timeIntervalSinceNow: 60))
}

actor RefusingRunBackend: ModelRuntimeBackend {
    private let packageID: String
    private let classifyGate: RefusalGate?
    private let unloadGate: RefusalGate?
    private var unloadCount = 0

    init(packageID: String, classifyGate: RefusalGate? = nil, unloadGate: RefusalGate? = nil) {
        self.packageID = packageID; self.classifyGate = classifyGate; self.unloadGate = unloadGate
    }
    func classify(_ request: ClassificationRequest) async throws -> RuntimeClassification {
        await classifyGate?.wait()
        throw ModelEngineRefusal(model: packageID, reason: "refused on run")
    }
    func generate(_ request: StructuredGenerationRequest) async throws -> RuntimeGeneration {
        throw ModelEngineRefusal(model: packageID, reason: "refused on run")
    }
    func cancel(requestID: UUID) async {}
    func observedMemory(now: Date) async -> RuntimeMemorySample {
        RuntimeMemorySample(residentBytes: nil, workerBytes: nil, sampledAt: now)
    }
    func unload() async { unloadCount += 1; await unloadGate?.wait() }
    func unloadCalls() -> Int { unloadCount }
}

actor RefusalBackendSequence {
    private let first: RefusingRunBackend
    private let second: RefusingRunBackend
    private var loads = 0
    init(first: RefusingRunBackend, second: RefusingRunBackend) { self.first = first; self.second = second }
    func next() -> RefusingRunBackend {
        loads += 1
        return loads == 1 ? first : second
    }
}

