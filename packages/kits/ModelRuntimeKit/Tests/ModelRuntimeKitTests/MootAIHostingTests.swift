import Foundation
import Testing
@testable import ModelRuntimeKit

/// The start arguments a mootai hosting gives.
@Suite("MootAIHosting")
struct MootAIHostingTests {

/// The interface's start arguments: the encoders, the GPU-first models sorted,
/// then the caller's worker options after `--`; no hosting gives no arguments.
@Test("the hosting's start arguments: the encoders, the GPU-first models in order, then the worker options after --")
func theHostingsStartArgumentsEndWithTheWorkerOptions() {
    let hosting = MootAIHosting(spanEncoder: URL(fileURLWithPath: "/e"), pairScorer: URL(fileURLWithPath: "/s"),
                                workerArguments: ["--asset", "/a.aimodel"])
    #expect(hosting.arguments(gpuFirst: ["nuextract", "arctic"]) == ["--span-encoder", "/e", "--pair-scorer", "/s",
        "--gpu-first", "arctic", "--gpu-first", "nuextract", "--", "--asset", "/a.aimodel"])
    #expect(!MootAIHosting(workerArguments: []).isEmpty)
    #expect(MootAIHosting().arguments(gpuFirst: []).isEmpty && MootAIHosting().isEmpty)
}
}
