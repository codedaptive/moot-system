import Foundation
import Testing
@testable import ModelRuntimeKit

/// Worker protocol 6 over a `ModelHost` (MODELRUNTIMEKIT_SPEC § The mootai
/// wire), and the backend loader's own placement (§ The model worker program).
@Suite("mootai wire")
struct MootAIWireTests {
    private typealias P = MootAIProtocol

    @Test("health, a refused version, models not hosted, and a classify for no package")
    func answersOverAnEmptyHost() async throws {
        let host = ModelHost(loaders: ModelHostLoaders())
        let health = P.Request(protocolVersion: P.version, requestID: 1, health: .init())
        #expect(await MootAIWire.unit(for: health, host: host) == nil)
        let healthy = await MootAIWire.decorate(await MootAIWire.answer(health, host: host), host: host)
        #expect(healthy.error == nil && healthy.slots == ChipSlotCount(neuralEngine: 2, gpu: 2, cpu: 2) && healthy.loadState == [])
        let old = P.Request(protocolVersion: 5, requestID: 2, health: .init())
        #expect(await MootAIWire.answer(old, host: host).error == "unsupported mootai protocol 5")
        let encode = P.Request(protocolVersion: P.version, requestID: 3,
                               encode: .init(model: "arctic-embed-s-w60", textKind: .span, texts: ["a"]))
        #expect(await MootAIWire.unit(for: encode, host: host) == .neuralEngine)
        #expect(await MootAIWire.answer(encode, host: host).errorCode == "modelOff")
        #expect(await MootAIWire.unit(for: encode, host: host) == nil)
        let classify = P.Request(protocolVersion: P.version, requestID: 4, classify: .init(packageID: "p", text: "t",
            labels: [], multiLabel: false, taskRecipe: "r", limit: 1, deadlineUnixMilliseconds: 0))
        #expect(await MootAIWire.answer(classify, host: host).runtimeFailure == "unsupportedPackage")
        // A shaped prompt no registered operation serves is off, and records no model.
        let shaped = P.Request(protocolVersion: P.version, requestID: 5, shapedPrompt: .object(["prompt": .string("p")]))
        #expect(await MootAIWire.answer(shaped, host: host).errorCode == "modelOff")
        #expect(MootAIWire.noSlot(encode, on: .gpu).errorCode == "noSlot")
        let states = await MootAIWire.decorate(healthy, host: host).loadState?.map { "\($0.model) \($0.state.rawValue)" }
        #expect(states == ["arctic-embed-s-w60 off"])
    }

    /// A package descriptor whose id is derived from its fields, so the host admits it.
    private static func descriptor() throws -> ModelPackageDescriptor {
        func build(_ id: String) -> ModelPackageDescriptor {
            ModelPackageDescriptor(packageID: id, checkpointRevision: "r", assets: [], tokenizerHash: "",
                architecture: "a", precision: "p", backendABI: "b", adapterVersion: "v",
                supportedTaskKinds: ["classification"], languages: [], inputLimit: 1, outputLimit: 0,
                installedBytes: 0, estimatedPeakBytes: 1)
        }
        return build(try build("").derivedPackageID())
    }

    /// Rust twin: `mootai_wire::tests::backend_loader_returns_placement_on_reload`.
    /// The judge-template argument picks what the load records: nil lands on
    /// the GPU, "again" on the CPU. The second load catches a loader that
    /// returns its first load's placement; the third re-records the second's
    /// placement unchanged, which catches a loader that returns only what
    /// changed in `ModelPlacements.shared`.
    @Test("a backend reload returns the placement recorded by that load")
    func backendLoaderReturnsPlacementOnReload() async throws {
        let loader = MootAIWire.backendLoader { _, judge in
            ModelPlacements.shared.record(ModelPlacement(model: "own-load-reload", requestedUnit: .neuralEngine,
                unit: judge == nil ? .gpu : .cpu, fallbackReason: "neuralEngine: refused" + (judge.map { " \($0)" } ?? "")))
            return WireTestBackend()
        }
        let descriptor = try Self.descriptor()
        let first = try await loader(descriptor, nil).placement
        let second = try await loader(descriptor, "again").placement
        let third = try await loader(descriptor, "again").placement
        #expect(first == HostedPlacement(unit: .gpu, fallbackReason: "neuralEngine: refused"))
        #expect(second == HostedPlacement(unit: .cpu, fallbackReason: "neuralEngine: refused again"))
        #expect(third == HostedPlacement(unit: .cpu, fallbackReason: "neuralEngine: refused again"))
    }

    /// Rust twin: `mootai_wire::tests::backend_loader_returns_own_concurrent_placement`.
    @Test("concurrent backend loads return their own placements")
    func backendLoaderReturnsOwnConcurrentPlacement() async throws {
        let started = WireTestLatch()
        let recorded = WireTestLatch()
        let loadA = MootAIWire.backendLoader { _, _ in
            await started.wait()
            ModelPlacements.shared.record(ModelPlacement(model: "own-load-concurrent-a", requestedUnit: .neuralEngine,
                unit: .gpu, fallbackReason: "neuralEngine: refused a"))
            await recorded.wait()
            return WireTestBackend()
        }
        let loadB = MootAIWire.backendLoader { _, _ in
            await started.wait()
            ModelPlacements.shared.record(ModelPlacement(model: "own-load-concurrent-b", requestedUnit: .neuralEngine,
                unit: .cpu, fallbackReason: "neuralEngine: refused b"))
            await recorded.wait()
            return WireTestBackend()
        }
        let descriptor = try Self.descriptor()
        async let resultA = loadA(descriptor, nil)
        async let resultB = loadB(descriptor, nil)
        let (a, b) = try await (resultA, resultB)
        #expect(a.placement == HostedPlacement(unit: .gpu, fallbackReason: "neuralEngine: refused a"))
        #expect(b.placement == HostedPlacement(unit: .cpu, fallbackReason: "neuralEngine: refused b"))
    }

    @Test("an unload takes no slot, even for a package that runs on a unit")
    func anUnloadTakesNoSlot() async throws {
        let host = ModelHost(loaders: ModelHostLoaders(backends: { _, _ in (WireTestBackend(), HostedPlacement(unit: .gpu)) }))
        let descriptor = try Self.descriptor()
        _ = try await host.loadBackend(descriptor, judgeTemplateSHA256: nil)
        let classify = P.Request(protocolVersion: P.version, requestID: 1, classify: .init(packageID: descriptor.packageID,
            text: "t", labels: [], multiLabel: false, taskRecipe: "r", limit: 1, deadlineUnixMilliseconds: 0))
        #expect(await MootAIWire.unit(for: classify, host: host) == .gpu)
        let unload = P.Request(protocolVersion: P.version, requestID: 2, classifierUnload: .init(packageID: descriptor.packageID))
        #expect(await MootAIWire.unit(for: unload, host: host) == nil)
    }

    @Test("an engine refusal answers resourceDenied and leaves the package waiting")
    func anEngineRefusalLeavesThePackageWaiting() async throws {
        let host = ModelHost(loaders: ModelHostLoaders(backends: { _, _ in
            throw ModelEngineRefusal(model: "m", reason: "no ANE resources")
        }))
        let load = P.Request(protocolVersion: P.version, requestID: 3,
                             classifierLoad: .init(descriptor: try Self.descriptor(), judgeTemplateSHA256: nil))
        let answer = await MootAIWire.answer(load, host: host)
        #expect(answer.runtimeFailure == "resourceDenied")
        #expect(answer.errorCode == "waiting")
    }

    enum RunOperation: String, Sendable { case classify, generate }

    @Test("an engine refusal on a run drops the package and leaves it waiting",
          arguments: [RunOperation.classify, .generate])
    func anEngineRefusalOnARunDropsThePackageAndLeavesItWaiting(_ operation: RunOperation) async throws {
        let descriptor = try Self.descriptor()
        let packageID = descriptor.packageID
        let backend = RefusingRunBackend(packageID: packageID)
        let host = ModelHost(loaders: ModelHostLoaders(backends: { _, _ in
            (backend, HostedPlacement(unit: .neuralEngine))
        }))
        _ = try await host.loadBackend(descriptor, judgeTemplateSHA256: nil)
        let request: P.Request
        switch operation {
        case .classify:
            request = P.Request(protocolVersion: P.version, requestID: 1, classify: .init(packageID: packageID,
                text: "t", labels: [], multiLabel: false, taskRecipe: "r", limit: 1, deadlineUnixMilliseconds: 0))
        case .generate:
            request = P.Request(protocolVersion: P.version, requestID: 1, generate: .init(packageID: packageID,
                renderedInput: "x", maximumOutputTokens: 1, deadlineUnixMilliseconds: 0))
        }
        let answer = await MootAIWire.answer(request, host: host)
        #expect(answer.runtimeFailure == "resourceDenied")
        #expect(answer.errorCode == "waiting")
        #expect(await host.backend(packageID) == nil)
        #expect(await host.loadStates().first { $0.model == packageID }?.state == .waiting)
        #expect(await backend.unloadCalls() == 1)
    }

    @Test("a run on a waiting package carries no error code")
    func aRunOnAWaitingPackageCarriesNoErrorCode() async throws {
        let host = ModelHost(loaders: ModelHostLoaders(backends: { _, _ in
            throw ModelEngineRefusal(model: "m", reason: "no ANE resources")
        }))
        let descriptor = try Self.descriptor()
        let load = P.Request(protocolVersion: P.version, requestID: 1,
            classifierLoad: .init(descriptor: descriptor, judgeTemplateSHA256: nil))
        _ = await MootAIWire.answer(load, host: host)
        #expect(await host.loadStates().first { $0.model == descriptor.packageID }?.state == .waiting)
        let classify = P.Request(protocolVersion: P.version, requestID: 2, classify: .init(packageID: descriptor.packageID,
            text: "t", labels: [], multiLabel: false, taskRecipe: "r", limit: 1, deadlineUnixMilliseconds: 0))
        let answer = await MootAIWire.answer(classify, host: host)
        #expect(answer.runtimeFailure == "unsupportedPackage")
        #expect(answer.errorCode == nil)
    }

    @Test("a load of a package no loader serves is refused as unsupportedPackage, and the package is off")
    func aPackageNoLoaderServesIsUnsupported() async throws {
        let host = ModelHost(loaders: ModelHostLoaders())
        let load = P.Request(protocolVersion: P.version, requestID: 3,
                             classifierLoad: .init(descriptor: try Self.descriptor(), judgeTemplateSHA256: nil))
        let answer = await MootAIWire.answer(load, host: host)
        #expect(answer.runtimeFailure == "unsupportedPackage")
        #expect(answer.errorCode == "modelOff")
    }
}

/// A meeting point for exactly two parties: the first `wait` suspends until
/// the second arrives, then both go on. It serves two callers only: a third
/// would resume the first continuation again, which traps.
private actor WireTestLatch {
    private var first: CheckedContinuation<Void, Never>?

    func wait() async {
        if let first {
            first.resume()
        } else {
            await withCheckedContinuation { first = $0 }
        }
    }
}

private struct WireTestBackend: ModelRuntimeBackend {
    func classify(_ request: ClassificationRequest) async throws -> RuntimeClassification { throw RuntimeFailure.unsupportedPackage }
    func generate(_ request: StructuredGenerationRequest) async throws -> RuntimeGeneration { throw RuntimeFailure.unsupportedPackage }
    func cancel(requestID: UUID) async {}
    func observedMemory(now: Date) async -> RuntimeMemorySample {
        RuntimeMemorySample(residentBytes: nil, workerBytes: nil, sampledAt: now)
    }
    func unload() async {}
}
