import Foundation
import Testing
@testable import ModelRuntimeKit

/// Hosted-model refusals leave a same-key backend alone (MODELRUNTIMEKIT_SPEC § The compute ladder).
@Test("a hosted model refusal leaves a same-key backend loaded", arguments: ["encode", "score"])
func aHostedModelRefusalLeavesASameKeyBackendLoaded(_ operation: String) async throws {
    let backend = RefusingRunBackend(packageID: "k")
    let host = ModelHost(loaders: ModelHostLoaders(
        spanEncoders: ["k": { _, _ in RefusingSpanEncoder() }],
        pairScorers: ["k": { _, _ in RefusingPairScorer() }],
        backends: { _, _ in (backend, HostedPlacement(unit: .neuralEngine)) }))
    let descriptor = ModelPackageDescriptor(packageID: "k", checkpointRevision: "r", assets: [], tokenizerHash: "",
        architecture: "a", precision: "p", backendABI: "b", adapterVersion: "v",
        supportedTaskKinds: ["classification"], languages: [], inputLimit: 1, outputLimit: 0,
        installedBytes: 0, estimatedPeakBytes: 1)
    _ = try await host.loadBackend(descriptor, judgeTemplateSHA256: nil)
    switch operation {
    case "encode":
        await #expect(throws: ModelEngineRefusal.self) { _ = try await host.encode(model: "k", kind: .span, texts: ["x"]) }
    case "score":
        await #expect(throws: ModelEngineRefusal.self) { _ = try await host.score(model: "k", query: "x", passages: ["y"]) }
    default: Issue.record("unexpected operation \(operation)")
    }
    #expect(await host.backend("k") != nil)
    #expect(await backend.unloadCalls() == 0)
}

@Test("a refusal from a replaced backend leaves the replacement loaded")
func aRefusalFromAReplacedBackendLeavesTheReplacementLoaded() async throws {
    let gate = RefusalGate()
    let first = RefusingRunBackend(packageID: "k", classifyGate: gate)
    let replacement = RefusingRunBackend(packageID: "k")
    let sequence = RefusalBackendSequence(first: first, second: replacement)
    let host = ModelHost(loaders: ModelHostLoaders(backends: { _, _ in
        (await sequence.next(), HostedPlacement(unit: .neuralEngine))
    }))
    let descriptor = ModelPackageDescriptor(packageID: "k", checkpointRevision: "r", assets: [], tokenizerHash: "",
        architecture: "a", precision: "p", backendABI: "b", adapterVersion: "v",
        supportedTaskKinds: ["classification"], languages: [], inputLimit: 1, outputLimit: 0,
        installedBytes: 0, estimatedPeakBytes: 1)
    _ = try await host.loadBackend(descriptor, judgeTemplateSHA256: nil)
    let run = Task { try await host.classify(packageID: "k", refusalClassification()) }
    let entered = await waitForRefusalState { await gate.didEnter() }
    #expect(entered, "first backend did not enter classify")
    await host.unloadBackend("k")
    _ = try await host.loadBackend(descriptor, judgeTemplateSHA256: nil)
    await gate.open()
    await #expect(throws: ModelEngineRefusal.self) { _ = try await run.value }
    #expect(await host.backend("k") != nil)
    #expect(await replacement.unloadCalls() == 0)
    #expect(await host.loadStates().first { $0.model == "k" }?.state != .waiting)
}
