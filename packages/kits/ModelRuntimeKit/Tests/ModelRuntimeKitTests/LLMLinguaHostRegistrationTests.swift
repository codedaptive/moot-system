#if os(macOS) && canImport(CoreAI)
import Foundation
import ModelRuntimeKit
import Testing
@testable import ModelRuntimeKitProviders

private func descriptor(architecture: String, precision: String) -> ModelPackageDescriptor {
    ModelPackageDescriptor(packageID: "p", checkpointRevision: "r", assets: [], tokenizerHash: "",
        architecture: architecture, precision: precision, backendABI: "coreai-llmlingua2-token-scores-v2",
        adapterVersion: "v", supportedTaskKinds: ["token-scoring", "structured-generation"], languages: [],
        inputLimit: 512, outputLimit: 0, installedBytes: 0, estimatedPeakBytes: 1)
}

/// LLMLingua-2's mootai registration matches its fp16 Neural Engine export
/// only; the w8a16 GPU graph and other kits' architectures are not its.
@Test("the LLMLingua registration matches the fp16 export of either architecture and nothing else", arguments: [
    ("llmlingua2-mbert-coreai", "fp16", true), ("llmlingua2-xlmr-coreai", "fp16", true),
    ("llmlingua2-mbert-coreai", "w8a16", false), ("gliclass-coreai", "fp16", false)
])
func llmlinguaRegistrationMatches(architecture: String, precision: String, expected: Bool) {
    #expect(LLMLinguaHostRegistration.registration.name == "llmlingua2-coreai")
    #expect(LLMLinguaHostRegistration.registration.matches(descriptor(architecture: architecture, precision: precision))
        == expected)
}

/// The public load refuses before any model load: a precision no form serves
/// is unsupported; a served precision (fp16, w8a16) with no model or tokenizer
/// listed fails the asset lookup. Rust twin: `llmlingua_load_backend_refuses_before_loading`.
@Test("the LLMLingua load refuses an unserved precision, and a served one with no assets listed", arguments: [
    ("int4", RuntimeFailure.unsupportedPackage), ("fp16", .assetMismatch), ("w8a16", .assetMismatch)
])
func llmlinguaLoadBackendRefusesBeforeLoading(precision: String, expected: RuntimeFailure) async {
    await #expect(throws: expected) {
        try await LLMLinguaHostRegistration.loadBackend(
            descriptor(architecture: "llmlingua2-mbert-coreai", precision: precision))
    }
}
#endif
