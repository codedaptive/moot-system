#if os(macOS) && canImport(CoreAI)
import Foundation
import ModelRuntimeKit

/// LLMLingua-2's loader in the mootai child: the registration matches its fp16
/// Neural Engine export (the split graph) of either architecture. The w8a16
/// GPU export is a single graph that stays in the process that runs it, which
/// can call `loadBackend` itself.
/// Rust twin: `model_runtime_kit_providers::llmlingua_host_registration`.
public enum LLMLinguaHostRegistration {
    /// The LLMLingua-2 Core AI architectures.
    static let architectures: Set<String> = ["llmlingua2-mbert-coreai", "llmlingua2-xlmr-coreai"]

    /// The registration named `llmlingua2-coreai`: the fp16 packages of either
    /// architecture, loaded through `MootAIWire.backendLoader` on the compute
    /// ladder (`CoreAIModelLoad`) from the form's preferred unit, the
    /// placement recorded as `llmlingua`.
    public static let registration = ModelBackendRegistration(
        name: "llmlingua2-coreai",
        matches: { architectures.contains($0.architecture) && $0.precision == "fp16" },
        load: MootAIWire.backendLoader { descriptor, _ in try await loadBackend(descriptor) })

    /// Loads an LLMLingua package's backend on the ladder: its form's preferred
    /// unit first (the Neural Engine for the fp16 split, unless the process's
    /// gpu-first set (`ModelProcessPolicy.gpuFirstModels`) names `llmlingua`;
    /// the GPU for w8a16 and fp32), then each lower unit. LLMLingua's factory has no engine guard of
    /// its own, so the whole factory load is the rung. It does not set
    /// `CoreAIModelLoad.engineGuard`; a calling process that wants the engine
    /// guard sets it before calling.
    /// Rust twin: `model_runtime_kit_providers::load_llmlingua_onnx_backend`.
    ///
    /// - Throws: `unsupportedPackage` for a precision no form serves;
    ///   `assetMismatch` from `ModelPackageDescriptor.modelLocations()`; the
    ///   last rung's failure when every unit fails.
    public static func loadBackend(_ descriptor: ModelPackageDescriptor) async throws -> any ModelRuntimeBackend {
        guard let engineForm = LLMLinguaCoreAIBackendFactory.prefersNeuralEngine(precision: descriptor.precision) else {
            throw RuntimeFailure.unsupportedPackage
        }
        let (model, tokenizer) = try descriptor.modelLocations()
        return try await CoreAIModelLoad.load(model, name: "llmlingua", preferring: engineForm ? .neuralEngine : .gpu) { options in
            try await LLMLinguaCoreAIBackendFactory(modelURL: model, tokenizerURL: tokenizer, options: options)
                .load(descriptor: descriptor)
        }
    }
}
#endif
